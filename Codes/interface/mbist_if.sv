interface mbist_if #(
    parameter ADDR_WIDTH  = 10,
    parameter NUM_FAULTS  = 8,
    parameter DEPTH       = 1024,
    parameter SPARE_START = 256
)(
    input logic clk
);
    logic rst;
    logic start;
    logic [NUM_FAULTS-1:0] fault_switch;
    logic repair_reset;
    logic done;
    logic fail_flag;
    logic [7:0] fail_count;
    logic [ADDR_WIDTH-1:0] fault_addr;
    logic fault_addr_valid;
    logic fault_hit;
    logic valid;
    logic [ADDR_WIDTH-1:0] repair_count;
    logic repair_full;
    logic [ADDR_WIDTH-1:0] repaired_logical_addr;
    logic [ADDR_WIDTH-1:0] repaired_physical_addr;
    logic repaired_valid;
endinterface
