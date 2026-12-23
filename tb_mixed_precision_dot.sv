`timescale 1ns/1ps
`default_nettype none

module tb_mixed_precision_dot;
    logic clk = 0;
    logic rst_n = 0;
    logic in_valid = 0;
    wire in_ready;
    logic in_last = 0;
    logic in_int4 = 0;
    logic in_keep_second = 0;
    logic [4:0] in_shift = 0;
    logic signed [7:0] in_activation0 = 0;
    logic signed [7:0] in_activation1 = 0;
    logic [7:0] in_weights = 0;
    wire out_valid;
    logic out_ready = 0;
    wire signed [31:0] out_sum;
    wire signed [7:0] out_quantized;

    int accepted = 0;
    int results_checked = 0;
    logic [31:0] pattern_state = 32'h4a27_c189;

    mixed_precision_dot dut (.*);

    always #5 clk = ~clk;
    always @(posedge clk) if (in_valid && in_ready) accepted <= accepted + 1;
    initial begin
        #1_000_000;
        $fatal(1, "Testbench timed out");
    end

    function automatic logic [31:0] next_pattern();
        pattern_state ^= pattern_state << 13;
        pattern_state ^= pattern_state >> 17;
        pattern_state ^= pattern_state << 5;
        return pattern_state;
    endfunction

    function automatic int reference_quantized(input int total, input int shift);
        longint magnitude;
        longint denominator;
        longint quotient;
        magnitude = total;
        if (magnitude < 0) magnitude = -magnitude;
        denominator = 64'd1 << shift;
        quotient = magnitude / denominator;
        if (2 * (magnitude % denominator) >= denominator) quotient++;
        if (total < 0) quotient = -quotient;
        if (quotient > 127) return 127;
        if (quotient < -128) return -128;
        return int'(quotient);
    endfunction

    task automatic drive_beat(input bit mode, input bit keep_second, input bit last,
                              input int shift, input int activation0, input int activation1,
                              input logic [7:0] weights);
        in_valid = 1;
        in_int4 = mode;
        in_keep_second = keep_second;
        in_last = last;
        in_shift = shift[4:0];
        in_activation0 = activation0[7:0];
        in_activation1 = activation1[7:0];
        in_weights = weights;
    endtask

    task automatic send_beat(input bit mode, input bit keep_second, input bit last,
                             input int shift, input int activation0, input int activation1,
                             input logic [7:0] weights);
        @(negedge clk);
        drive_beat(mode, keep_second, last, shift, activation0, activation1, weights);
        do @(posedge clk); while (!in_ready);
        #1;
        if (!last && out_valid) $fatal(1, "Output appeared before the last beat");
    endtask

    task automatic expect_result(input int total, input int shift);
        int expected;
        expected = reference_quantized(total, shift);
        if (out_valid !== 1'b1 || out_sum !== total || out_quantized !== expected[7:0]) begin
            $fatal(1, "Result %0d: got valid=%b sum=%0d q=%0d, expected sum=%0d q=%0d",
                   results_checked, out_valid, out_sum, out_quantized, total, expected);
        end
        results_checked++;
    endtask

    task automatic take_result();
        @(negedge clk);
        in_valid = 0;
        out_ready = 1;
        @(posedge clk);
        #1;
        if (out_valid) $fatal(1, "Consumed result was not cleared");
        @(negedge clk);
        out_ready = 0;
    endtask

    task automatic compare_equal_weight_vector();
        localparam int BENCHMARK_SHIFT = 4;
        int start_count;
        int uncompressed_beats;
        int packed_beats;
        int total;
        logic [7:0] weights;
        total = 0;
        start_count = accepted;
        for (int k = 0; k < 16; k++) begin
            weights = 8'(k - 8);
            send_beat(0, 0, k == 15, BENCHMARK_SHIFT, 3*k - 22, 0, weights);
            total += (3*k - 22) * (k - 8);
        end
        uncompressed_beats = accepted - start_count;
        expect_result(total, BENCHMARK_SHIFT);
        take_result();

        start_count = accepted;
        for (int k = 0; k < 16; k += 2) begin
            weights = {4'(k + 1 - 8), 4'(k - 8)};
            send_beat(1, 1, k == 14, BENCHMARK_SHIFT, 3*k - 22, 3*(k + 1) - 22, weights);
        end
        packed_beats = accepted - start_count;
        expect_result(total, BENCHMARK_SHIFT);
        take_result();
        if (uncompressed_beats != 16 || packed_beats != 8) $fatal(1, "Incorrect beat counts");
        $display("BENCHMARK dot16: INT8=%0d beats, INT4=%0d beats, sum=%0d, output=%0d",
                 uncompressed_beats, packed_beats, total, reference_quantized(total, BENCHMARK_SHIFT));
    endtask

    task automatic exercise_stall_and_replacement();
        send_beat(0, 0, 1, 1, -3, 0, 8'h01);
        expect_result(-3, 1);
        @(negedge clk);
        drive_beat(1, 0, 1, 1, 3, 127, 8'h81);
        repeat (4) begin
            @(posedge clk);
            #1;
            if (in_ready || !out_valid || out_sum != -3 || out_quantized != -2)
                $fatal(1, "Output changed or a new request was accepted during a stall");
        end
        @(negedge clk);
        out_ready = 1;
        @(posedge clk);
        #1;
        expect_result(3, 1);
        take_result();
    endtask

    task automatic exercise_reset();
        send_beat(1, 1, 0, 7, -128, -128, 8'h88);
        @(negedge clk);
        rst_n = 0;
        in_valid = 0;
        @(posedge clk);
        #1;
        if (out_valid || in_ready) $fatal(1, "Reset did not clear the interface");
        @(negedge clk);
        rst_n = 1;
        send_beat(0, 0, 1, 0, -128, 127, 8'h80);
        expect_result(16384, 0);
        take_result();
        send_beat(0, 0, 1, 0, -128, 127, 8'h7f);
        expect_result(-16256, 0);
        take_result();
    endtask

    task automatic check_generated_packet(input bit mode);
        logic [31:0] settings;
        logic [31:0] vector_word;
        logic [7:0] weights;
        int terms;
        int offset;
        int shift;
        int total;
        int a0, a1, w0, w1;
        bit second;
        settings = next_pattern();
        terms = 1 + int'(settings[3:0]);
        shift = int'(settings[12:8]);
        total = 0;
        offset = 0;
        while (offset < terms) begin
            vector_word = next_pattern();
            a0 = int'($signed(vector_word[7:0]));
            a1 = int'($signed(vector_word[15:8]));
            weights = vector_word[23:16];
            w0 = mode ? int'($signed(weights[3:0])) : int'($signed(weights));
            w1 = int'($signed(weights[7:4]));
            second = mode && offset + 1 < terms;
            total += a0*w0 + (second ? a1*w1 : 0);

            if (vector_word[26]) begin
                @(negedge clk);
                in_valid = 0;
            end
            // Toggle configuration after the first beat to verify packet latching.
            send_beat(offset == 0 ? mode : !mode, second,
                      offset + (second ? 2 : 1) == terms,
                      offset == 0 ? shift : shift ^ 31, a0, a1, weights);
            offset += second ? 2 : 1;
        end
        expect_result(total, shift);
        take_result();
    endtask

    initial begin
        repeat (2) @(negedge clk);
        rst_n = 1;
        compare_equal_weight_vector();
        exercise_stall_and_replacement();
        exercise_reset();
        for (int trial = 0; trial < 1024; trial++) check_generated_packet(trial[0]);
        $display("PASS: %0d results checked, including 1024 generated packets", results_checked);
        $finish;
    end
endmodule

`default_nettype wire
