`timescale 1ns / 1ps

module assert_coverage;

    //==================================================
    // Clock and DUT signals
    //==================================================
    reg clk_i = 0;
    reg rst_i = 0;
    reg start_i = 0;
    reg repair_reset_i = 0;
    reg [7:0] fault_switch_i = 0;

    wire done_o;
    wire [7:0] fail_count_o;
    wire fail_flag_o;
    wire [9:0] fault_addr_o;
    wire fault_addr_valid_o;
    wire fault_hit_o;
    wire [9:0] repair_count_o;
    wire repair_full_o;
    wire [9:0] repaired_logical_addr_o;
    wire [9:0] repaired_physical_addr_o;
    wire repaired_valid_o;
    wire valid_o;

    integer pass_count = 0;
    integer fail_count = 0;
    integer test_count = 0;

    //==================================================
    // 100 MHz Clock
    //==================================================
    always #5 clk_i = ~clk_i;

    //==================================================
    // DUT
    //==================================================
    top_mbist DUT (
        .clk_i_0                    (clk_i),
        .rst_i_0                    (rst_i),
        .start_i_0                  (start_i),
        .fault_switch_i_0           (fault_switch_i),
        .repair_reset_i_0            (repair_reset_i),

        .done_o_0                   (done_o),
        .fail_count_o_0             (fail_count_o),
        .fail_flag_o_0              (fail_flag_o),
        .fault_addr_o               (fault_addr_o),
        .fault_addr_valid_o         (fault_addr_valid_o),
        .fault_hit_o_0              (fault_hit_o),
        .repair_count_o_0            (repair_count_o),
        .repair_full_o_0             (repair_full_o),
        .repaired_logical_addr_o_0   (repaired_logical_addr_o),
        .repaired_physical_addr_o_0  (repaired_physical_addr_o),
        .repaired_valid_o_0          (repaired_valid_o),
        .valid_o_0                  (valid_o)
    );

    //==================================================
    // Transaction Class
    //==================================================
    class mbist_transaction;

        rand bit inject_fault;
        rand bit [7:0] fault_mask;

        constraint fault_constraint {
            if (inject_fault)
                fault_mask != 8'b0;
            else
                fault_mask == 8'b0;
        }

        constraint fault_distribution {
            inject_fault dist {
                0 := 30,
                1 := 70
            };
        }

        function void display();
            $display("--------------------------------------");
            $display("Randomized Transaction");
            $display("Fault Injection = %0d", inject_fault);
            $display("Fault Mask      = %b", fault_mask);
            $display("--------------------------------------");
        endfunction

    endclass

    //==================================================
    // Functional Coverage
    //==================================================
    class mbist_coverage;

        bit fault;
        bit failure;
        bit hit;
        bit repair;
        bit full;

        bit [7:0] fail_count;
        bit [9:0] repair_count;

        covergroup mbist_cg;

            cp_fault: coverpoint fault {
                bins no_fault = {0};
                bins fault_injected = {1};
            }

            cp_failure: coverpoint failure {
                bins no_failure = {0};
                bins failure_detected = {1};
            }

            cp_hit: coverpoint hit {
                bins no_hit = {0};
                bins hit_detected = {1};
            }

            cp_repair: coverpoint repair {
                bins no_repair = {0};
                bins repair_done = {1};
            }

            cp_full: coverpoint full {
                bins not_full = {0};
                bins full = {1};
            }

            cp_fail_count: coverpoint fail_count {
                bins zero = {0};
                bins low = {[1:5]};
                bins mid = {[6:50]};
                bins high = {[51:255]};
            }

            cp_repair_count: coverpoint repair_count {
                bins zero = {0};
                bins one = {1};
                bins multiple = {[2:10]};
                bins high = {[11:1023]};
            }

            fault_failure_cross:
                cross cp_fault, cp_failure;

            failure_repair_cross:
                cross cp_failure, cp_repair;

            fault_hit_cross:
                cross cp_fault, cp_hit;

        endgroup

        function new();
            mbist_cg = new();
        endfunction

        function void sample(
            bit f,
            bit fail,
            bit h,
            bit r,
            bit full_status,
            bit [7:0] fc,
            bit [9:0] rc
        );

            fault       = f;
            failure     = fail;
            hit         = h;
            repair      = r;
            full        = full_status;
            fail_count  = fc;
            repair_count = rc;

            mbist_cg.sample();

        endfunction

        function void report();
            $display("--------------------------------------");
            $display("FUNCTIONAL COVERAGE");
            $display("Coverage = %.2f%%", mbist_cg.get_coverage());
            $display("--------------------------------------");
        endfunction

    endclass

    mbist_transaction tr;
    mbist_coverage cov;

    //==================================================
    // Assertions
    //==================================================

    // Assertions are disabled during reset.
    property failure_count_valid;
        @(posedge clk_i)
        disable iff (!rst_i)
        fail_flag_o |-> (fail_count_o != 0);
    endproperty

    assert property (failure_count_valid)
        else $error("[ASSERT] Failure flag without failure count");

    property repair_count_valid;
        @(posedge clk_i)
        disable iff (!rst_i)
        repaired_valid_o |-> (repair_count_o != 0);
    endproperty

    assert property (repair_count_valid)
        else $error("[ASSERT] Repair valid without repair count");

    //==================================================
    // Reset Task
    //==================================================
    task reset_dut();

        $display("\n[TB] Applying reset");

        @(negedge clk_i);

        rst_i           = 0;
        start_i         = 0;
        fault_switch_i  = 0;
        repair_reset_i  = 0;

        // Preserve the reset sequence used by the
        // working testbench.
        repeat (5) @(negedge clk_i);

        rst_i = 1;

        repeat (5) @(negedge clk_i);

        $display("[TB] Reset completed\n");

    endtask

    //==================================================
    // Repair Reset Task
    //==================================================
    task apply_repair_reset();

        $display("[TB] Applying repair reset");

        @(negedge clk_i);
        repair_reset_i = 1;

        @(negedge clk_i);
        repair_reset_i = 0;

        $display("[TB] Repair reset completed");

    endtask

    //==================================================
    // MBIST Start Task
    //==================================================
    task start_mbist(input [7:0] mask);

        @(negedge clk_i);

        fault_switch_i = mask;
        start_i        = 1;

        $display("[TB] Starting MBIST");
        $display("[TB] Fault switch = %b", mask);

        // Single-cycle start pulse
        @(negedge clk_i);
        start_i = 0;

    endtask

    //==================================================
    // Wait for Completion
    //==================================================
    task wait_for_done();

        integer timeout_count;

        timeout_count = 0;

        $display("[TB] Waiting for MBIST completion");

        while ((done_o !== 1'b1) &&
               (timeout_count < 5000)) begin

            @(posedge clk_i);
            timeout_count++;

        end

        if (done_o !== 1'b1) begin

            $display("[TB] TIMEOUT: MBIST did not complete");

        end
        else begin

            $display("[TB] MBIST completed");
            $display("[TB] Execution cycles = %0d",
                     timeout_count);

        end

    endtask

    //==================================================
    // Display DUT Results
    //==================================================
    task display_results();

        $display("--------------------------------------");
        $display("MBIST OUTPUT STATUS");
        $display("--------------------------------------");

        $display("done_o                   = %0b", done_o);
        $display("valid_o                  = %0b", valid_o);
        $display("fail_flag_o              = %0b", fail_flag_o);
        $display("fail_count_o             = %0d", fail_count_o);
        $display("fault_addr_o             = %0d", fault_addr_o);
        $display("fault_addr_valid_o       = %0b", fault_addr_valid_o);
        $display("fault_hit_o              = %0b", fault_hit_o);
        $display("repair_count_o           = %0d", repair_count_o);
        $display("repair_full_o            = %0b", repair_full_o);
        $display("repaired_logical_addr_o  = %0d",
                 repaired_logical_addr_o);
        $display("repaired_physical_addr_o = %0d",
                 repaired_physical_addr_o);
        $display("repaired_valid_o         = %0b",
                 repaired_valid_o);

        $display("--------------------------------------");

    endtask

    //==================================================
    // Run Test
    //==================================================
    task run_test(
        input [7:0] mask,
        input string test_name
    );

        test_count++;

        $display("\n======================================");
        $display("TEST %0d: %s", test_count, test_name);
        $display("======================================");

        apply_repair_reset();

        start_mbist(mask);

        wait_for_done();

        display_results();

        if ((done_o === 1'b1) && (valid_o === 1'b1)) begin

            pass_count++;

            $display("[PASS] %s", test_name);

        end
        else begin

            fail_count++;

            $display("[FAIL] %s", test_name);

        end

        cov.sample(
            (mask != 0),
            fail_flag_o,
            fault_hit_o,
            repaired_valid_o,
            repair_full_o,
            fail_count_o,
            repair_count_o
        );

    endtask

    //==================================================
    // Main Test Sequence
    //==================================================
    initial begin

        $dumpfile("assert_coverage.vcd");
        $dumpvars(0, assert_coverage);

        tr  = new();
        cov = new();

        reset_dut();

        // Fixed test cases
        run_test(8'b00000000, "NORMAL OPERATION");

        run_test(8'b00000001, "SINGLE FAULT");

        run_test(8'b00001111, "MULTIPLE FAULTS");

        run_test(8'b11111111, "ALL FAULT SWITCHES");

        // Randomized testing
        $display("\n======================================");
        $display("RANDOMIZED TESTING");
        $display("======================================");

        repeat (10) begin

            if (!tr.randomize()) begin
                $display("[TB] Randomization failed");
            end
            else begin

                tr.display();

                run_test(
                    tr.fault_mask,
                    "RANDOMIZED TEST"
                );

            end

        end

        // Final repair reset test
        $display("\n======================================");
        $display("REPAIR RESET TEST");
        $display("======================================");

        run_test(
            8'b00000001,
            "FAULT DETECTION BEFORE RESET"
        );

        apply_repair_reset();

        //==================================================
        // Final Summary
        //==================================================
        $display("\n======================================");
        $display("MBIST VERIFICATION SUMMARY");
        $display("======================================");

        $display("Tests Passed = %0d", pass_count);
        $display("Tests Failed = %0d", fail_count);

        if (fail_count == 0)
            $display("FINAL STATUS = ALL TESTS PASSED");
        else
            $display("FINAL STATUS = FAILURES DETECTED");

        $display("======================================");

        cov.report();

        $finish;

    end

endmodule