`timescale 1ns / 1ps

//==============================================================================
// tb_mbist_coverage
//
// Functional-coverage testbench for top_mbist (design_2 block design wrapper).
// Style, ports and helper-task names follow tb_mbist_top.sv, and every DUT
// signal is accessed through mbist_if (rtl/mbist_if.sv).
//
// Coverage method : SystemVerilog covergroups (coverpoints + crosses),
//                   driven by a fault-injection sweep.
//
//   cg_activation   what we APPLY    : switch id x activation position (8x8)
//   cg_run          what DUT REPORTS : fail_count / repair_count / outcome
//   cg_fault_event  every LFSR fault address seen on fault_addr_o
//   cg_repair_event logical fault address x spare slot (8x8) on repaired_*
//   cg_retest       re-run without reset: faults masked by the repairs
//   cg_reset        repair_reset issued with / without repairs stored
//   cg_start        start pulse in IDLE / while running / in DONE
//
// Test phases
//   1. Directed sweep  : fault-free, each single switch, scattered orders for
//                        n = 2..7, all 8 switches in 8 rotated orders
//                        (closes the 8x8 crosses), descending order, and a
//                        start pulse while the MBIST is running.
//   2. Random phase    : at least NUM_RANDOM_TESTS runs, then continues
//                        (up to MAX_RANDOM_TESTS) until coverage reaches 100%.
//
// Self-checking against a golden model:
//   switch k injects a fault at LFSR address k (LFSR seed 8'h01, taps 7,5,4,3),
//   and repairs are allocated to spare slots 256,257,... in ACTIVATION order.
//==============================================================================

module tb_mbist_coverage;

    // =========================================================
    // PARAMETERS
    // =========================================================
    localparam ADDR_WIDTH       = 10;
    localparam NUM_FAULTS       = 8;
    localparam DEPTH            = 1024;
    localparam SPARE_START      = 256;
    localparam TIMEOUT_CYCLES   = 3000;
    localparam SETTLE_CYCLES    = NUM_FAULTS + 6;  // repair allocation margin
    localparam NUM_RANDOM_TESTS = 20;              // minimum random runs
    localparam MAX_RANDOM_TESTS = 100;             // cap for coverage closure
    localparam VERBOSE          = 0;               // 1 = print every PASS/event

    // =========================================================
    // CLOCK : 100 MHz
    // =========================================================
    logic clk = 1'b0;
    always #5 clk = ~clk;

    // =========================================================
    // INTERFACE
    // =========================================================
    mbist_if #(
        .ADDR_WIDTH (ADDR_WIDTH),
        .NUM_FAULTS (NUM_FAULTS),
        .DEPTH      (DEPTH),
        .SPARE_START(SPARE_START)
    ) mif (.clk(clk));

    // =========================================================
    // DUT
    // =========================================================
    top_mbist dut (
        .clk_i_0                    (mif.clk),
        .rst_i_0                    (mif.rst),
        .start_i_0                  (mif.start),
        .fault_switch_i_0           (mif.fault_switch),
        .repair_reset_i_0           (mif.repair_reset),

        .done_o_0                   (mif.done),
        .fail_flag_o_0              (mif.fail_flag),
        .fail_count_o_0             (mif.fail_count),
        .fault_addr_o               (mif.fault_addr),
        .fault_addr_valid_o         (mif.fault_addr_valid),
        .fault_hit_o_0              (mif.fault_hit),
        .valid_o_0                  (mif.valid),
        .repair_count_o_0           (mif.repair_count),
        .repair_full_o_0            (mif.repair_full),
        .repaired_logical_addr_o_0  (mif.repaired_logical_addr),
        .repaired_physical_addr_o_0 (mif.repaired_physical_addr),
        .repaired_valid_o_0         (mif.repaired_valid)
    );

    // =========================================================
    // TEST BOOKKEEPING
    // =========================================================
    integer pass_cnt;
    integer fail_cnt;
    integer test_id;
    integer fail_at_test_start;
    integer random_seed = 32'h1234_ABCD;
    string  cur_name;

    integer cur_faults[$];          // switch ids in ACTIVATION order

    integer observed_repairs;
    integer fault_events;
    logic [ADDR_WIDTH-1:0] observed_logical  [0:NUM_FAULTS-1];
    logic [ADDR_WIDTH-1:0] observed_physical [0:NUM_FAULTS-1];

    bit mbist_busy;                 // a started MBIST has not reached DONE yet

    // =========================================================
    // COVERAGE SAMPLE VARIABLES
    // =========================================================
    int cov_sw;
    int cov_pos;
    int cov_num_faults;
    int cov_fail_count;
    int cov_repair_count;
    int cov_outcome;                // 0 = clean, 1 = detected and repaired
    int cov_repair_full;
    int cov_fault_addr;
    int cov_rep_logical;
    int cov_rep_physical;
    int cov_retest_n;
    bit cov_retest_clean;
    int cov_rst_repairs;
    int cov_start_state;            // 0 = IDLE, 1 = running, 2 = DONE

    // =========================================================
    // COVERGROUPS
    // =========================================================

    // ---- stimulus: which switch was activated at which position ----
    covergroup cg_activation;
        option.per_instance = 1;

        cp_sw  : coverpoint cov_sw  { bins b_sw[]  = {[0:NUM_FAULTS-1]}; }
        cp_pos : coverpoint cov_pos { bins b_pos[] = {[0:NUM_FAULTS-1]}; }

        x_sw_pos : cross cp_sw, cp_pos;
    endgroup

    // ---- response of one complete run ----
    covergroup cg_run;
        option.per_instance = 1;

        cp_num_faults : coverpoint cov_num_faults {
            bins none = {0};
            bins one  = {1};
            bins few  = {[2:3]};
            bins many = {[4:7]};
            bins every = {NUM_FAULTS};
        }

        cp_fail_count : coverpoint cov_fail_count {
            bins b_fc[] = {[0:NUM_FAULTS]};
        }

        cp_repair_count : coverpoint cov_repair_count {
            bins b_rc[] = {[0:NUM_FAULTS]};
        }

        cp_outcome : coverpoint cov_outcome {
            bins clean                = {0};
            bins detected_and_repaired = {1};
        }

        // 8 faults can never fill 768 spare words, so only "not full" exists
        cp_repair_full : coverpoint cov_repair_full {
            bins not_full = {0};
        }
    endgroup

    // ---- every injectable fault address reported by the comparator ----
    covergroup cg_fault_event;
        option.per_instance = 1;

        cp_fault_addr : coverpoint cov_fault_addr {
            bins b_addr[] = {1, 2, 4, 8, 17, 35, 71, 142};
        }
    endgroup

    // ---- repair mapping: which fault went to which spare slot ----
    covergroup cg_repair_event;
        option.per_instance = 1;

        cp_logical : coverpoint cov_rep_logical {
            bins b_log[] = {1, 2, 4, 8, 17, 35, 71, 142};
        }

        cp_physical : coverpoint cov_rep_physical {
            bins b_phys[] = {[SPARE_START : SPARE_START + NUM_FAULTS - 1]};
        }

        x_logical_physical : cross cp_logical, cp_physical;
    endgroup

    // ---- re-run without reset: repairs must mask all faults ----
    covergroup cg_retest;
        option.per_instance = 1;

        cp_retest_n : coverpoint cov_retest_n {
            bins one   = {1};
            bins few   = {[2:3]};
            bins many  = {[4:7]};
            bins every = {NUM_FAULTS};
        }

        cp_retest_clean : coverpoint cov_retest_clean {
            bins clean = {1};
        }

        x_retest : cross cp_retest_n, cp_retest_clean;
    endgroup

    // ---- full reset issued with / without stored repairs ----
    covergroup cg_reset;
        option.per_instance = 1;

        cp_repairs_before : coverpoint cov_rst_repairs {
            bins zero    = {0};
            bins nonzero = {[1:NUM_FAULTS]};
        }
    endgroup

    // ---- start pulse timing ----
    covergroup cg_start;
        option.per_instance = 1;

        cp_start_state : coverpoint cov_start_state {
            bins idle         = {0};
            bins while_busy   = {1};
            bins done_restart = {2};
        }
    endgroup

    cg_activation   act_cg;
    cg_run          run_cg;
    cg_fault_event  fault_cg;
    cg_repair_event repair_cg;
    cg_retest       retest_cg;
    cg_reset        reset_cg;
    cg_start        start_cg;

    function automatic real total_coverage();
        begin
            total_coverage = (act_cg.get_coverage()
                            + run_cg.get_coverage()
                            + fault_cg.get_coverage()
                            + repair_cg.get_coverage()
                            + retest_cg.get_coverage()
                            + reset_cg.get_coverage()
                            + start_cg.get_coverage()) / 7.0;
        end
    endfunction

    // =========================================================
    // GOLDEN MODEL : address injected by fault switch 'sw'
    // fault_addr_lfsr: seed 8'h01, feedback = q7 ^ q5 ^ q4 ^ q3, shift left
    // =========================================================
    function automatic logic [ADDR_WIDTH-1:0] lfsr_addr(input integer sw);
        logic [7:0] s;
        logic       fb;
        integer     n;
        begin
            s = 8'h01;
            for (n = 0; n < sw; n = n + 1) begin
                fb = s[7] ^ s[5] ^ s[4] ^ s[3];
                s  = {s[6:0], fb};
            end
            lfsr_addr = {{(ADDR_WIDTH-8){1'b0}}, s};
        end
    endfunction

    // =========================================================
    // EVENT MONITOR (repair mapping + comparator fault reports)
    // =========================================================
    always @(posedge clk) begin
        if (mif.repaired_valid === 1'b1) begin
            if (observed_repairs < NUM_FAULTS) begin
                observed_logical[observed_repairs]  = mif.repaired_logical_addr;
                observed_physical[observed_repairs] = mif.repaired_physical_addr;
                observed_repairs = observed_repairs + 1;
            end

            cov_rep_logical  = mif.repaired_logical_addr;
            cov_rep_physical = mif.repaired_physical_addr;
            repair_cg.sample();

            if (VERBOSE)
                $display("[%0t] REPAIR: logical=%0d -> physical=%0d",
                         $time, mif.repaired_logical_addr,
                         mif.repaired_physical_addr);
        end

        if (mif.fault_addr_valid === 1'b1) begin
            fault_events = fault_events + 1;

            cov_fault_addr = mif.fault_addr;
            fault_cg.sample();

            if (VERBOSE)
                $display("[%0t] FAULT : addr=%0d", $time, mif.fault_addr);
        end
    end

    // =========================================================
    // SELF-CHECKING
    // =========================================================
    task automatic check(
        input string name,
        input logic  condition
    );
        begin
            if (condition === 1'b1) begin
                pass_cnt = pass_cnt + 1;
                if (VERBOSE) $display("PASS: %s", name);
            end
            else begin
                fail_cnt = fail_cnt + 1;
                $display("FAIL: %s  (test %0d: %s)", name, test_id, cur_name);
            end
        end
    endtask

    task automatic begin_test(input string name);
        begin
            test_id            = test_id + 1;
            cur_name           = name;
            fail_at_test_start = fail_cnt;
            $display("\n--- TEST %0d: %s ---", test_id, name);
        end
    endtask

    task automatic end_test;
        begin
            if (fail_cnt == fail_at_test_start)
                $display("[PASS] %s", cur_name);
            else
                $display("[FAIL] %s", cur_name);
        end
    endtask

    // =========================================================
    // STIMULUS HELPERS (same behaviour as tb_mbist_top.sv)
    // =========================================================
    task automatic clear_repair_log;
        integer i;
        begin
            observed_repairs = 0;
            fault_events     = 0;

            for (i = 0; i < NUM_FAULTS; i = i + 1) begin
                observed_logical[i]  = '0;
                observed_physical[i] = '0;
            end
        end
    endtask

    task automatic clear_switches;
        begin
            @(negedge clk);
            mif.fault_switch = '0;
            repeat (2) @(posedge clk);
        end
    endtask

    task automatic do_mbist_reset;
        begin
            @(negedge clk);
            mif.rst = 1'b1;
            repeat (3) @(posedge clk);

            @(negedge clk);
            mif.rst = 1'b0;
            repeat (2) @(posedge clk);

            mbist_busy = 1'b0;
        end
    endtask

    task automatic do_repair_reset;
        begin
            @(negedge clk);
            mif.repair_reset = 1'b1;
            repeat (3) @(posedge clk);

            @(negedge clk);
            mif.repair_reset = 1'b0;
            repeat (2) @(posedge clk);
        end
    endtask

    // repair_reset + MBIST reset, then verify everything came back clean
    task automatic full_repair_reset;
        begin
            if (!$isunknown(mif.repair_count)) begin
                cov_rst_repairs = mif.repair_count;
                reset_cg.sample();
            end

            clear_switches();
            do_repair_reset();
            do_mbist_reset();
            clear_repair_log();

            check("reset: repair_count cleared", mif.repair_count == 0);
            check("reset: repair_full cleared",  mif.repair_full === 1'b0);
            check("reset: fail_count cleared",   mif.fail_count == 0);
            check("reset: fail_flag cleared",    mif.fail_flag === 1'b0);
        end
    endtask

    task automatic set_switch(input integer index);
        begin
            @(negedge clk);
            mif.fault_switch[index] = 1'b1;
            repeat (2) @(posedge clk);
        end
    endtask

    // one-cycle start pulse; samples the FSM situation it is issued in
    task automatic pulse_start;
        begin
            @(negedge clk);

            if (mif.done === 1'b1)  cov_start_state = 2;
            else if (mbist_busy)    cov_start_state = 1;
            else                    cov_start_state = 0;
            start_cg.sample();

            mif.start = 1'b1;
            if (cov_start_state != 1) mbist_busy = 1'b1;   // start accepted

            @(negedge clk);
            mif.start = 1'b0;
        end
    endtask

    task automatic wait_done(output bit completed);
        integer cycles;
        begin
            completed = 1'b0;
            cycles    = 0;

            while ((cycles < TIMEOUT_CYCLES) && (completed == 1'b0)) begin
                @(negedge clk);
                cycles = cycles + 1;

                if (mif.done === 1'b1)
                    completed = 1'b1;
            end

            if (!completed) begin
                $display("ERROR: MBIST timeout");
            end
            else begin
                mbist_busy = 1'b0;
                // let the repair controller finish allocating
                repeat (SETTLE_CYCLES) @(posedge clk);
            end
        end
    endtask

    // =========================================================
    // RUN ONE MBIST WITH THE FAULTS IN cur_faults (activation order)
    // busy_start_cycle > 0 : issue a second start pulse that many
    //                        cycles after the first (must be ignored)
    // =========================================================
    task automatic run_mbist(input integer busy_start_cycle);
        integer i;
        bit     completed;
        begin
            clear_switches();
            do_mbist_reset();

            for (i = 0; i < cur_faults.size(); i = i + 1) begin
                set_switch(cur_faults[i]);

                cov_sw  = cur_faults[i];
                cov_pos = i;
                act_cg.sample();
            end

            pulse_start();

            if (busy_start_cycle > 0) begin
                repeat (busy_start_cycle) @(posedge clk);
                pulse_start();
            end

            wait_done(completed);
            check("MBIST completed without timeout", completed);
        end
    endtask

    // =========================================================
    // CHECK A RUN THAT FOLLOWED full_repair_reset()
    // =========================================================
    task automatic check_fresh_run;
        integer n;
        integer p;
        begin
            n = cur_faults.size();

            check("fail_count == number of faults", mif.fail_count == n);
            check("fail_flag matches faults",       mif.fail_flag === (n > 0));
            check("repair_count == number of faults", mif.repair_count == n);
            check("repair_full stays low",          mif.repair_full === 1'b0);
            check("repair events == number of faults", observed_repairs == n);
            check("fault reports == number of faults", fault_events == n);

            // repairs are allocated in activation order
            for (p = 0; p < n; p = p + 1) begin
                check($sformatf("repair %0d logical address (switch %0d)",
                                p, cur_faults[p]),
                      observed_logical[p] === lfsr_addr(cur_faults[p]));

                check($sformatf("repair %0d physical address", p),
                      observed_physical[p] === (SPARE_START + p));
            end

            // functional coverage of the run result
            cov_num_faults   = n;
            cov_fail_count   = mif.fail_count;
            cov_repair_count = mif.repair_count;
            cov_repair_full  = mif.repair_full;
            cov_outcome      = ((n == 0) && (mif.fail_count == 0)) ? 0 :
                               ((mif.fail_count == n)
                                && (mif.repair_count == n))        ? 1 : 2;
            run_cg.sample();
        end
    endtask

    // =========================================================
    // RE-RUN WITHOUT ANY RESET: the stored repairs must hide every fault
    // (start is accepted in DONE; counters and repair table are kept)
    // =========================================================
    task automatic retest_without_reset;
        integer fc_before;
        integer rc_before;
        integer fe_before;
        integer ob_before;
        bit     completed;
        begin
            fc_before = mif.fail_count;
            rc_before = mif.repair_count;
            fe_before = fault_events;
            ob_before = observed_repairs;

            pulse_start();
            wait_done(completed);

            check("retest completed without timeout", completed);
            check("retest: no new mismatches",    fault_events == fe_before);
            check("retest: fail_count unchanged", mif.fail_count == fc_before);
            check("retest: repair_count kept",    mif.repair_count == rc_before);
            check("retest: no new repair events", observed_repairs == ob_before);

            cov_retest_n     = cur_faults.size();
            cov_retest_clean = (fault_events == fe_before);
            retest_cg.sample();
        end
    endtask

    // =========================================================
    // ONE COMPLETE TEST : reset -> inject cur_faults -> check -> (retest)
    // =========================================================
    task automatic fresh_run(
        input string  name,
        input integer busy_start_cycle,
        input bit     do_retest
    );
        begin
            begin_test(name);

            full_repair_reset();
            run_mbist(busy_start_cycle);
            check_fresh_run();

            if (do_retest && (cur_faults.size() > 0))
                retest_without_reset();

            end_test();
        end
    endtask

    // =========================================================
    // RANDOM TEST : random number of faults in random activation order
    // =========================================================
    task automatic randomized_test(input integer id);
        integer n;
        integer candidate;
        integer j;
        bit     duplicate;
        bit     ok;
        bit     do_retest;
        begin
            cur_faults.delete();

            ok = std::randomize(n) with { n inside {[1:NUM_FAULTS]}; };
            ok = ok & randomize(do_retest);

            while (cur_faults.size() < n) begin
                candidate = $urandom_range(0, NUM_FAULTS-1);
                duplicate = 1'b0;

                for (j = 0; j < cur_faults.size(); j = j + 1) begin
                    if (cur_faults[j] == candidate)
                        duplicate = 1'b1;
                end

                if (!duplicate)
                    cur_faults.push_back(candidate);
            end

            fresh_run($sformatf("random %0d: %0d faults, first switch %0d",
                                id, n, cur_faults[0]),
                      0, do_retest);

            check("randomize succeeded", ok);
        end
    endtask

    // =========================================================
    // MAIN
    // =========================================================
    initial begin : main_test
        integer k;
        integer n;
        integer r;
        integer seed_result;

        pass_cnt           = 0;
        fail_cnt           = 0;
        test_id            = 0;
        fail_at_test_start = 0;
        cur_name           = "";
        mbist_busy         = 1'b0;
        observed_repairs   = 0;
        fault_events       = 0;
        clear_repair_log();

        mif.rst          = 1'b0;
        mif.start        = 1'b0;
        mif.fault_switch = '0;
        mif.repair_reset = 1'b0;

        act_cg    = new();
        run_cg    = new();
        fault_cg  = new();
        repair_cg = new();
        retest_cg = new();
        reset_cg  = new();
        start_cg  = new();

        seed_result = $urandom(random_seed);

        $display("======================================");
        $display(" MBIST FUNCTIONAL-COVERAGE TESTBENCH");
        $display(" Clock frequency = 100 MHz");
        $display(" Random seed     = %0d", random_seed);
        $display("======================================");

        begin_test("initial reset");
        full_repair_reset();
        end_test();

        check("golden model: switch 3 -> address 8",
              lfsr_addr(3) === 10'd8);
        check("golden model: switch 7 -> address 142",
              lfsr_addr(7) === 10'd142);

        // -----------------------------------------------------
        // PHASE 1 : DIRECTED FAULT-INJECTION SWEEP
        // -----------------------------------------------------
        $display("\n##### PHASE 1: DIRECTED SWEEP #####");

        // fault-free memory
        cur_faults.delete();
        fresh_run("fault-free MBIST", 0, 0);

        // every fault switch on its own
        for (k = 0; k < NUM_FAULTS; k = k + 1) begin
            cur_faults.delete();
            cur_faults.push_back(k);
            fresh_run($sformatf("single fault, switch %0d", k), 0, 1);
        end

        // 2..7 faults in scattered (but unique) orders
        for (n = 2; n <= NUM_FAULTS-1; n = n + 1) begin
            cur_faults.delete();
            for (k = 0; k < n; k = k + 1)
                cur_faults.push_back((k*3 + 1) % NUM_FAULTS);
            fresh_run($sformatf("%0d faults, scattered order", n), 0, 1);
        end

        // all 8 faults in 8 rotated orders : every (switch, position) pair
        for (r = 0; r < NUM_FAULTS; r = r + 1) begin
            cur_faults.delete();
            for (k = 0; k < NUM_FAULTS; k = k + 1)
                cur_faults.push_back((r + k) % NUM_FAULTS);
            fresh_run($sformatf("all 8 faults, rotation %0d", r),
                      0, (r == 0));
        end

        // all 8 faults, descending order
        cur_faults.delete();
        for (k = 0; k < NUM_FAULTS; k = k + 1)
            cur_faults.push_back(NUM_FAULTS-1-k);
        fresh_run("all 8 faults, descending order", 0, 1);

        // a start pulse while the MBIST is running must be ignored
        cur_faults.delete();
        cur_faults.push_back(2);
        cur_faults.push_back(5);
        fresh_run("start pulse during run is ignored", 50, 1);

        // -----------------------------------------------------
        // PHASE 2 : RANDOM, COVERAGE-DRIVEN CLOSURE
        // -----------------------------------------------------
        $display("\n##### PHASE 2: RANDOM / COVERAGE CLOSURE #####");

        r = 0;
        while ((r < NUM_RANDOM_TESTS) ||
               ((total_coverage() < 99.99) && (r < MAX_RANDOM_TESTS))) begin
            r = r + 1;
            randomized_test(r);
        end
        $display("\nRandom runs executed = %0d", r);

        // -----------------------------------------------------
        // SUMMARY
        // -----------------------------------------------------
        $display("\n======================================");
        $display(" FUNCTIONAL COVERAGE");
        $display("--------------------------------------");
        $display(" cg_activation   : %6.2f %%", act_cg.get_coverage());
        $display(" cg_run          : %6.2f %%", run_cg.get_coverage());
        $display(" cg_fault_event  : %6.2f %%", fault_cg.get_coverage());
        $display(" cg_repair_event : %6.2f %%", repair_cg.get_coverage());
        $display(" cg_retest       : %6.2f %%", retest_cg.get_coverage());
        $display(" cg_reset        : %6.2f %%", reset_cg.get_coverage());
        $display(" cg_start        : %6.2f %%", start_cg.get_coverage());
        $display("--------------------------------------");
        $display(" TOTAL           : %6.2f %%", total_coverage());
        $display("======================================");

        $display("\n======================================");
        $display(" FINAL TEST SUMMARY");
        $display(" Tests run       = %0d", test_id);
        $display(" Passed checks   = %0d", pass_cnt);
        $display(" Failed checks   = %0d", fail_cnt);
        $display("======================================");

        if (fail_cnt == 0)
            $display("ALL TESTS PASSED");
        else
            $display("TESTS FAILED");

        if (total_coverage() < 99.99)
            $display("COVERAGE HOLES REMAIN - see the per-group numbers above");

        $finish;
    end

    // =========================================================
    // GLOBAL WATCHDOG
    // =========================================================
    initial begin
        #200_000_000;
        $display("ERROR: GLOBAL TIMEOUT");
        $finish;
    end

endmodule