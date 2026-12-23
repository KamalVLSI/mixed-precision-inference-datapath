`default_nettype none

module mixed_precision_dot (
    input  wire               clk,
    input  wire               rst_n,
    input  wire               in_valid,
    output wire               in_ready,
    input  wire               in_last,
    input  wire               in_int4,
    input  wire               in_keep_second,
    input  wire [4:0]         in_shift,
    input  wire signed [7:0]  in_activation0,
    input  wire signed [7:0]  in_activation1,
    input  wire [7:0]         in_weights,
    output reg                out_valid,
    input  wire               out_ready,
    output reg signed [31:0]  out_sum,
    output reg signed [7:0]   out_quantized
);
    reg active;
    reg packet_int4;
    reg [4:0] packet_shift;
    reg signed [31:0] partial_sum;

    wire int4 = active ? packet_int4 : in_int4;
    wire [4:0] shift = active ? packet_shift : in_shift;
    wire signed [7:0] weight0 = int4
        ? $signed({{4{in_weights[3]}}, in_weights[3:0]}) : $signed(in_weights);
    wire signed [3:0] weight1 = int4 && in_keep_second ? $signed(in_weights[7:4]) : 4'sd0;
    wire signed [15:0] product0 = in_activation0 * weight0;
    wire signed [11:0] product1 = in_activation1 * weight1;
    wire signed [31:0] term0 = {{16{product0[15]}}, product0};
    wire signed [31:0] term1 = {{20{product1[11]}}, product1};
    wire signed [31:0] next_sum = partial_sum + term0 + term1;

    // One pending output can be replaced on the same edge it is consumed.
    assign in_ready = rst_n && (!out_valid || out_ready);

    function automatic signed [7:0] requantize(
        input signed [31:0] value,
        input [4:0] right_shift
    );
        reg signed [32:0] extended_value;
        reg [32:0] magnitude;
        reg [32:0] rounded;
        begin
            // Widen before negation so the magnitude of INT32_MIN is representable.
            extended_value = {value[31], value};
            magnitude = extended_value[32] ? $unsigned(-extended_value) : $unsigned(extended_value);
            rounded = right_shift == 0
                ? magnitude : (magnitude + (33'd1 << (right_shift - 5'd1))) >> right_shift;

            if (value[31]) begin
                requantize = rounded >= 33'd128 ? 8'sh80 : -$signed(rounded[7:0]);
            end else begin
                requantize = rounded >= 33'd127 ? 8'sh7f : $signed(rounded[7:0]);
            end
        end
    endfunction

    always @(posedge clk) begin
        if (!rst_n) begin
            active <= 1'b0;
            packet_int4 <= 1'b0;
            packet_shift <= 5'd0;
            partial_sum <= 32'sd0;
            out_valid <= 1'b0;
            out_sum <= 32'sd0;
            out_quantized <= 8'sd0;
        end else begin
            if (out_ready) out_valid <= 1'b0;

            if (in_ready && in_valid) begin
                if (in_last) begin
                    out_sum <= next_sum;
                    out_quantized <= requantize(next_sum, shift);
                    out_valid <= 1'b1;
                    partial_sum <= 32'sd0;
                    active <= 1'b0;
                end else begin
                    if (!active) begin
                        packet_int4 <= in_int4;
                        packet_shift <= in_shift;
                    end
                    partial_sum <= next_sum;
                    active <= 1'b1;
                end
            end
        end
    end
endmodule

`default_nettype wire
