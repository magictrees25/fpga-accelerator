`timescale 1ns / 1ps
module tb_smart_sl;
    logic aclk = 0, aresetn = 0;
    always #10 aclk = ~aclk;

    logic [31:0] s_axi_awaddr, s_axi_wdata, s_axi_araddr, s_axi_rdata;
    logic [2:0] s_axi_awprot = 0, s_axi_arprot = 0;
    logic [3:0] s_axi_wstrb = 4'hf;
    logic [1:0] s_axi_bresp, s_axi_rresp;
    logic s_axi_awvalid = 0, s_axi_wvalid = 0, s_axi_bready = 0;
    logic s_axi_arvalid = 0, s_axi_rready = 0;
    wire s_axi_awready, s_axi_wready, s_axi_bvalid, s_axi_arready, s_axi_rvalid;
    p9a_axi_bridge dut (.*);

    import "DPI-C" context task p9a_sim_board(
        output int ok, output int unsigned polls, matched, timeout_polls, timeout_reads);
    export "DPI-C" task p9a_axi_access;

    int writes, starts, completions, loads, activation_words, weight_words, result_reads;
    always @(posedge aclk) begin
        if (dut.tile.start) starts++;
        if (dut.tile.done) completions++;
        if (dut.tile.load_done) loads++;
        if (dut.tile.fmap_wr_en) activation_words++;
        if (dut.tile.weight_wr_en) weight_words++;
        if (dut.tile.out_rd_en) result_reads++;
    end

    task automatic p9a_axi_access(input int unsigned write, address, data,
                                  output int unsigned read_value, error);
        read_value = 0;
        error = 0;
        @(negedge aclk);
        if (write) begin
            s_axi_awaddr = address;
            s_axi_wdata = data;
            // Alternate address-first, data-first and simultaneous writes.
            s_axi_awvalid = writes % 3 != 1;
            s_axi_wvalid = writes % 3 != 0;
            @(posedge aclk);
            if ((s_axi_awvalid && !s_axi_awready) || (s_axi_wvalid && !s_axi_wready))
                $fatal(1, "AXI write channel blocked");
            @(negedge aclk);
            s_axi_awvalid = writes % 3 == 1;
            s_axi_wvalid = writes % 3 == 0;
            @(posedge aclk);
            if ((s_axi_awvalid && !s_axi_awready) || (s_axi_wvalid && !s_axi_wready))
                $fatal(1, "AXI write channel blocked");
            @(negedge aclk);
            s_axi_awvalid = 0;
            s_axi_wvalid = 0;
            writes++;
            while (!s_axi_bvalid) @(negedge aclk);
            error = s_axi_bresp !== 0;
            s_axi_bready = 1;
            @(posedge aclk);
            @(negedge aclk);
            s_axi_bready = 0;
        end else begin
            s_axi_araddr = address;
            s_axi_arvalid = 1;
            do @(posedge aclk); while (!s_axi_arready);
            @(negedge aclk);
            s_axi_arvalid = 0;
            while (!s_axi_rvalid) @(negedge aclk);
            error = s_axi_rresp !== 0 || $isunknown(s_axi_rdata);
            read_value = s_axi_rdata;
            s_axi_rready = 1;
            @(posedge aclk);
            @(negedge aclk);
            s_axi_rready = 0;
        end
    endtask

    initial begin
        repeat (500000) @(posedge aclk);
        $fatal(1, "AXI simulation watchdog");
    end

    initial begin
        int ok;
        int unsigned polls, matched, timeout_polls, timeout_reads;
        repeat (8) @(negedge aclk);
        aresetn = 1;
        p9a_sim_board(ok, polls, matched, timeout_polls, timeout_reads);
        $display("P9A AXI: starts=%0d done=%0d loads=%0d activations=%0d weights=%0d reads=%0d",
                 starts, completions, loads, activation_words, weight_words, result_reads);
        $display("P9A AXI: polls=%0d matched=%0d/128 timeout_polls=%0d timeout_reads=%0d",
                 polls, matched, timeout_polls, timeout_reads);
        if (!ok || matched != 128 || timeout_polls != 32 || timeout_reads != 0 ||
            starts != 2 || completions != 1 || loads != 128 || result_reads != 128 ||
            activation_words != 73728 || weight_words != 18432 ||
            dut.tile.load_req !== 1'b1 || dut.tile.stall !== 1'b1)
            $fatal(1, "P9A AXI failed");
        $display("P9A AXI PASS");
        $finish;
    end
endmodule
