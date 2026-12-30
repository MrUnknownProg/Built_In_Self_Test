# Memory Built-In Self-Test (MBIST) with Self-Repair

A Verilog design that tests an on-chip Block RAM, locates failing addresses and **remaps them to spare locations**, so that the next test run passes.

`Verilog` `SystemVerilog` `Vivado 2025.2` `Spartan-7 (xc7s50csga324-1)`

## Highlights

- **Closed loop:** inject, detect, diagnose, repair, retest
- **Built-in redundancy:** 1K × 32 BRAM, split into 256 words under test (0–255) and 768 spare words (256–1023)
- **Controllable fault injection:** 8 switch-enabled faults at LFSR-generated addresses
- **Persistent repair map:** survives a normal reset and is cleared only by `repair_reset_i`
- **Self-checking integration test:** 13 of 13 tests pass

## Architecture

![Block diagram](Block_design/Block_diagram.png)

The controller sequences the test, the comparator checks each word read back, the repair controller records failing addresses, and the address remapper redirects later accesses to spares.

### Test sequence (control FSM)

```mermaid
flowchart LR
    A[Idle] -->|start| B[Generate<br>fault addresses] --> C[Write<br>zeros] --> D[Read and<br>compare] --> E[Done]
    E -.->|retest| B
```

The test writes all zeros to addresses 0–255, then reads and compares each word. Reading takes three cycles per address.

### Self-repair flow

```mermaid
flowchart LR
    A[Mismatch] --> B[Log failing<br>address] --> C[Test<br>done] --> D[Assign spare<br>in activation order] --> E[Remap<br>address]
```

Spares are handed out from address 256 upward, in the order the faults were switched on. An address that is already repaired is skipped, and `repair_full_o` is set when the spares run out. For example, if the fault at address 35 is enabled first and the one at address 4 second, then 35 maps to 256 and 4 maps to 257.

## Fault model

A fault **inverts the 32-bit read data** at a chosen address. The addresses come from an 8-bit LFSR (taps 7, 5, 4, 3; seed `0x01`), so every run is repeatable.

| Switch | 0 | 1 | 2 | 3 | 4 | 5 | 6 | 7 |
|---|---|---|---|---|---|---|---|---|
| Faulty address | 1 | 2 | 4 | 8 | 17 | 35 | 71 | 142 |

Faults are injected only in the region under test. The spare region is fault-free in this model.

## Modules

| Module | File | Function |
|---|---|---|
| `control_logic` | `control_logic.v` | Moore FSM that sequences the test |
| `addr_gen` | `addr_gen.v` | Up/down address counter with done flag |
| `data_gen` | `data_gen.v` | All-0, all-1 and checkerboard patterns |
| `fault_addr_lfsr` | `LFSR.v` | Generates the 8 fault addresses |
| `fault_order_capture` | `fault_order_capture.v` | Records the order in which switches are turned on |
| `fault_inject` | `fault_inject.v` | Inverts read data at enabled fault addresses |
| `comparator` | `comparator.v` | Flags mismatches, counts failures, logs the address |
| `repair_controller` | `repair_controller.v` | Allocates spares and holds the repair table |
| `address_remapper` | `address_remapper.v` | Selects the original or spare address |

The BRAM is a Xilinx Block Memory Generator (simple dual port) instantiated in the block design.

## Vivado block design

![Vivado block design](Block_design/Block_Design.png)

## Top-level interface

| Signal | Dir | Width | Description |
|---|---|---|---|
| `clk_i_0` | in | 1 | Clock |
| `rst_i_0` | in | 1 | Synchronous test reset; keeps repairs |
| `start_i_0` | in | 1 | Starts a test run |
| `repair_reset_i_0` | in | 1 | Clears the repair table |
| `fault_switch_i_0` | in | 8 | Enables faults 0–7 |
| `done_o_0` | out | 1 | Test complete |
| `fail_flag_o_0` | out | 1 | At least one mismatch since reset |
| `fail_count_o_0` | out | 8 | Mismatches since reset (saturates at 255) |
| `fault_addr_o` | out | 10 | Latest failing address |
| `fault_addr_valid_o` | out | 1 | Pulse on each mismatch |
| `fault_hit_o_0` | out | 1 | Injector is active at the current address |
| `valid_o_0` | out | 1 | LFSR addresses are ready |
| `repair_count_o_0` | out | 10 | Number of repaired addresses |
| `repair_full_o_0` | out | 1 | Spares exhausted |
| `repaired_logical_addr_o_0` | out | 10 | Latest repaired address |
| `repaired_physical_addr_o_0` | out | 10 | Spare assigned to it |
| `repaired_valid_o_0` | out | 1 | Pulse on each new repair |

## Verification

The integration testbench `tb_top_module.v` covers:

- Fault-free baseline
- LFSR address sequence
- Single, multiple and all-eight faults
- Spare allocation, uniqueness and activation order
- Repair retention across reset
- Clean retest after repair (0 failures)

**Result: 13 passed, 0 failed.** This was simulated in Icarus Verilog with behavioural stand-ins for the two Xilinx IP blocks.

The repository also holds SystemVerilog testbenches for constrained-random testing, assertions and functional coverage. See *Known limitations* for their status.

## Repository structure

```text
Built_In_Self_Test/
├── Block_design/
│   ├── Block_diagram.png          High-level architecture
│   └── Block_Design.png           Vivado IP Integrator view
├── Codes/
│   ├── rtl/
│   │   ├── control_logic.v        Test FSM
│   │   ├── addr_gen.v             Address counter
│   │   ├── data_gen.v             Test patterns
│   │   ├── LFSR.v                 Fault address generator
│   │   ├── fault_order_capture.v  Switch order logger
│   │   ├── fault_inject.v         Fault model
│   │   ├── comparator.v           Response checker
│   │   ├── repair_controller.v    Spare allocation
│   │   ├── address_remapper.v     Address redirect
│   │   ├── design_2.bd            Vivado block design
│   │   ├── design_2.v             Generated netlist
│   │   └── design_2_wrapper.v     Generated top wrapper
│   └── testbench/
│       ├── tb_top_module.v        Self-checking integration test
│       ├── tb_mbist_top.sv        SystemVerilog top-level test
│       ├── tb_random.sv           Random test
│       ├── assertion_coverage.sv  Assertions and coverage
│       ├── tb_func_coverage.sv    Functional coverage
│       └── tb_*.v                 Unit tests (addr, data, compare, LFSR, MISR)
└── README.md
```

## Running the simulation (Vivado)

1. Create a project for part `xc7s50csga324-1`.
2. Add the files in `Codes/rtl/`, and recreate or import `design_2.bd` with its Block Memory Generator.
3. The testbenches instantiate `top_mbist`, so rename the module in `design_2_wrapper.v` from `design_2_wrapper` to `top_mbist`.
4. Set `tb_top_module.v` (module `tb_top_mbist`) as the simulation top.
5. Run behavioural simulation until `$finish` and read the summary in the console.
