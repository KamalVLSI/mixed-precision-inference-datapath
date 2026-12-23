# Mixed-Precision Inference Datapath

A streaming SystemVerilog dot-product block for edge inference. Signed INT8 activations multiply either one INT8 weight or two packed INT4 weights per accepted input transfer. The block returns a signed 32-bit sum and a saturated INT8 result.

## Measured results

Both modes computed the same 16-term dot product with weights in the INT4 range. An 8-bit weight transfer carries one weight in INT8 mode and two in packed INT4 mode.

| Mode | Accepted input transfers | Weight payload | Dot product | INT8 output, shift 4 |
| --- | ---: | ---: | ---: | ---: |
| INT8 weights | 16 | 128 bits | 1,016 | 64 |
| Packed INT4 weights | 8 | 64 bits | 1,016 | 64 |

ModelSim passed **1,030 result checks**, including 1,024 deterministic generated packets and directed checks for sign extension, saturation, rounding ties, reset during a packet, odd-length packed input, and ready/valid backpressure.

Quartus Prime Lite 20.1.1 Analysis & Synthesis for Cyclone IV E `EP4CE22F17C6` reported **569 logic elements**, **80 registers**, and **one embedded 9-bit multiplier element**. These are synthesis estimates. The transfer count measures the weight interface for this dot product.

## Datapath and interface

```mermaid
flowchart LR
    W[8-bit weight transfer] --> D[INT8 or packed INT4 decode]
    D --> P[Signed multiply lanes]
    A[INT8 activations] --> P
    P --> S[32-bit accumulator]
    S --> Q[Round and saturate]
    S --> O[Raw sum]
    Q --> R[INT8 result]
```

- An input transfers on a rising edge when `in_valid` and `in_ready` are high. A result transfers on a rising edge when `out_valid` and `out_ready` are high.
- `in_int4` and `in_shift` are captured on the first transfer of each packet. `in_last` marks its final transfer.
- In INT8 mode, `in_weights[7:0]` multiplies `in_activation0`. In INT4 mode, the signed low nibble multiplies `in_activation0`. The signed high nibble multiplies `in_activation1` when `in_keep_second` is high. Clear it on an unpaired final term.
- The accumulator wraps at 32 bits. Requantization divides the signed sum by `2^in_shift`, rounds to nearest with ties away from zero, and clips to the inclusive range −128 to 127.
- A pending output stays stable while `out_ready` is low. Consuming an output and accepting the first transfer of a new packet can happen on the same edge. Synchronous active-low reset clears partial and pending results.

## Reproduce

Run ModelSim or Questa from the repository root.

```sh
mkdir build
cd build
vlib work
vlog -sv ../mixed_precision_dot.sv ../tb_mixed_precision_dot.sv
vsim -c tb_mixed_precision_dot -do 'run -all; quit -f'
```

Expected summary from the self-checking testbench:

```text
BENCHMARK dot16: INT8=16 beats, INT4=8 beats, sum=1016, output=64
PASS: 1030 results checked, including 1024 generated packets
```

For FPGA synthesis, run `quartus_map inference_dot` from the `quartus` folder with Cyclone IV E support installed. The resource summary is in `output_files/inference_dot.map.summary`.

## Research context

Recent work uses low-precision arithmetic to fit more inference work into limited compute and memory budgets. EdgeRV uses INT8 execution and selects INT4 storage for some weights. Berkeley's MxGemmini explores configurable microscaling formats for mixed-precision LLM inference. This repository uses an independently implemented, AI-assisted integer datapath to examine the weight-packing and rounding behavior at block level. [EdgeRV paper](https://www.sciencedirect.com/science/article/pii/S1383762126003516) · [MxGemmini preprint](https://arxiv.org/abs/2612.33574) · [Gemmini repository](https://github.com/ucb-bar/gemmini)
