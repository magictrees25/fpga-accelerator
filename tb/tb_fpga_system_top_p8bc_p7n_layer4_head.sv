`timescale 1ns / 1ps

// The block drivers check the synchronous read response after each rising edge.
// Timestamp the edge that accepts its address, including the tail lanes of the last Tile.
module p8bc_p7n_block_timer #(parameter int TILES = 768) (
    input logic clk, rst_n, start, busy, done, out_rd_en,
    input logic [15:0] out_rd_addr,
    input logic [2:0] out_rd_lane_sel
);
    localparam int READS_PER_TILE = 16*8;
    int starts = 0, reads = 0;
    time first_start = 0, last_read = 0;

    always @(posedge clk) if (rst_n) begin
        if (start) begin
            if (busy !== 1'b0 || done !== 1'b0 || starts >= TILES || reads != starts*READS_PER_TILE)
                $fatal(1, "%m unexpected start at Tile %0d after %0d reads", starts, reads);
            if (starts == 0) first_start = $time;
            starts++;
        end
        if (out_rd_en) begin
            if (reads >= starts*READS_PER_TILE || out_rd_addr !== 16'((reads%READS_PER_TILE)/8) ||
                out_rd_lane_sel !== 3'(reads%8))
                $fatal(1, "%m unexpected synchronous read %0d", reads);
            reads++;
            if (reads == TILES*READS_PER_TILE) last_read = $time;
        end
    end
endmodule

// Each path has its own downstream drivers. Its handoffs never wait for the other path.
module p8bc_p7n_path #(parameter bit REUSE4 = 0);
    localparam int INPUTS = 14*14*256, FMAP = 7*7*512, CLASSES = 1000, LANES = 8;
    if (REUSE4) begin : g40
        tb_fpga_system_top_p8c_layer4_0_block #(.CHAIN_MODE(1)) block40();
    end else begin : g40
        tb_fpga_system_top_p7g_layer4_0_block #(.CHAIN_MODE(1), .PIPELINED_POST(1)) block40();
    end
    tb_fpga_system_top_p7h_layer4_1_block #(.CHAIN_MODE(1)) layer41();
    tb_fpga_system_top_p7i_classification_head #(.CHAIN_MODE(1)) head();

    p8bc_p7n_block_timer #(.TILES(768)) t40 (
        .clk(g40.block40.clk), .rst_n(g40.block40.rst_n), .start(g40.block40.start),
        .busy(g40.block40.busy), .done(g40.block40.done), .out_rd_en(g40.block40.out_rd_en),
        .out_rd_addr(g40.block40.out_rd_addr), .out_rd_lane_sel(g40.block40.out_rd_lane_sel)
    );
    p8bc_p7n_block_timer #(.TILES(512)) t41 (
        .clk(layer41.clk), .rst_n(layer41.rst_n), .start(layer41.start),
        .busy(layer41.busy), .done(layer41.done), .out_rd_en(layer41.out_rd_en),
        .out_rd_addr(layer41.out_rd_addr), .out_rd_lane_sel(layer41.out_rd_lane_sel)
    );
    wire vectors_ready = g40.block40.vectors_ready && layer41.vectors_ready && head.vectors_ready;
    bit complete;
    time head_start = 0, last_logit = 0;
    int groups_accepted = 0;

    always @(posedge head.clk) if (head.rst_n) begin
        if (head.start) begin
            if (head.busy !== 1'b0 || head.done !== 1'b0 || head_start != 0)
                $fatal(1, "%m invalid classification head start");
            head_start = $time;
        end
        if (head.logits_valid && head.logits_ready) begin
            if (groups_accepted >= CLASSES/LANES || head.logits_class_base !== 10'(groups_accepted*LANES))
                $fatal(1, "%m incorrect class base %0d for group %0d", head.logits_class_base, groups_accepted);
            groups_accepted++;
            if (groups_accepted == CLASSES/LANES) last_logit = $time;
        end
    end

    initial begin
        wait (g40.block40.chain_done);
        if (g40.block40.chain_samples != INPUTS || t40.starts != 768 || t40.reads != 768*128)
            $fatal(1, "%m incomplete layer4.0");
        for (int i = 0; i < FMAP; i++)
            layer41.accept_chain_sample(i, g40.block40.get_chain_sample(i));
        $display("HANDOFF %m layer4.0 -> layer4.1: %0d DUT bytes", layer41.chain_samples);

        wait (layer41.chain_done);
        if (layer41.chain_samples != FMAP || layer41.phase_valid[0] != FMAP || layer41.phase_valid[1] != FMAP ||
            t41.starts != 512 || t41.reads != 512*128)
            $fatal(1, "%m incomplete layer4.1");
        for (int i = 0; i < FMAP; i++)
            head.accept_chain_sample(i, layer41.get_chain_sample(i));
        $display("HANDOFF %m layer4.1 -> GAP/FC: %0d DUT bytes", head.chain_samples);

        wait (head.chain_done);
        if (head.chain_samples != FMAP || head.done_count != 1 || head.pool_count != 512 ||
            head.logits_checked != CLASSES || groups_accepted != CLASSES/LANES)
            $fatal(1, "%m incomplete GAP/FC");
        if (!(0 < t40.first_start && t40.first_start < t40.last_read && t40.last_read < t41.first_start &&
              t41.first_start < t41.last_read && t41.last_read < head_start && head_start < last_logit))
            $fatal(1, "%m missing or misordered timing edges");
        complete = 1;
    end
endmodule

module tb_fpga_system_top_p8bc_p7n_layer4_head;
    localparam int INPUTS = 14*14*256, CLASSES = 1000;
    localparam time CLOCK_PERIOD = 10ns;
    p8bc_p7n_path #(.REUSE4(0)) p8b();
    p8bc_p7n_path #(.REUSE4(1)) p8c();
    int scores_file, cycles_file;

    task automatic replay_capture;
        string path, tag;
        int fd, fields, h, w, c, samples;
        logic [31:0] word;
        if (!$value$plusargs("P7M_LAYER3_CAPTURE=%s", path)) begin
            fd = $fopen("../../../../fpga_ai_accelerator.xpr", "r");
            if (fd) $fclose(fd);
            path = fd ? "../../../../p7m_layer3_1_dut.txt" : "p7m_layer3_1_dut.txt";
        end
        fd = $fopen(path, "r");
        if (!fd) $fatal(1, "Cannot open P7-M layer3.1 capture %s", path);
        fields = $fscanf(fd, "%s %d %d %d", tag, h, w, c);
        if (fields != 4 || tag != "P7M_LAYER3_1_DUT_HWC" || h != 14 || w != 14 || c != 256)
            $fatal(1, "Invalid P7-M header in %s", path);
        for (int i = 0; i < INPUTS; i++) begin
            fields = $fscanf(fd, "%h", word);
            if (fields != 1 || $isunknown(word) || word > 127)
                $fatal(1, "Invalid P7-M capture at HWC index %0d in %s", i, path);
            p8b.g40.block40.accept_chain_sample(i, $signed(word[7:0]));
            p8c.g40.block40.accept_chain_sample(i, $signed(word[7:0]));
        end
        fields = $fscanf(fd, "%s %d", tag, samples);
        if (fields != 2 || tag != "END_P7M_DUT" || samples != INPUTS)
            $fatal(1, "Invalid P7-M footer in %s", path);
        if ($fscanf(fd, "%s", tag) == 1) $fatal(1, "Trailing P7-M data in %s", path);
        $fclose(fd);
        $display("INPUT P8-B/P8-C: %0d shared layer3.1 DUT bytes from %s", INPUTS, path);
    endtask

    function automatic longint cycles(input time first_edge, last_edge);
        if (last_edge <= first_edge || (last_edge-first_edge)%CLOCK_PERIOD != 0)
            $fatal(1, "Invalid 10 ns interval %0t -> %0t", first_edge, last_edge);
        return longint'((last_edge-first_edge)/CLOCK_PERIOD);
    endfunction

    task automatic metric(input string name, input time b0, b1, c0, c1);
        longint b, c;
        b = cycles(b0, b1);
        c = cycles(c0, c1);
        $fdisplay(cycles_file, "%s,%0d,%0d,%0d", name, b, c, b-c);
        $display("PERF P8-B/P8-C %s P8B=%0d P8C=%0d cycles_saved=%0d", name, b, c, b-c);
    endtask

    initial begin : compare_paths
        logic signed [31:0] expected, b, c;
        scores_file = $fopen("p8bc_p7n_logits.csv", "w");
        cycles_file = $fopen("p8bc_p7n_cycles.csv", "w");
        if (!scores_file || !cycles_file) $fatal(1, "Cannot open P8-B/P8-C regression outputs");
        $fdisplay(scores_file, "class_id,reference_int32,p8b_int32,p8c_int32");
        $fdisplay(cycles_file, "metric,p8b_cycles,p8c_cycles,cycles_saved");
        wait (p8b.vectors_ready && p8c.vectors_ready);
        replay_capture();
        wait (p8b.complete && p8c.complete);

        for (int id = 0; id < CLASSES; id++) begin
            expected = p8b.head.logits_ref[id]; // Frame 0 of the independent P7-N head vectors.
            b = p8b.head.get_chain_logit(id);
            c = p8c.head.get_chain_logit(id);
            if ($isunknown({expected,b,c}) || b !== expected || c !== expected)
                $fatal(1, "Class %0d reference=%0d P8B=%0d P8C=%0d", id, expected, b, c);
            $fdisplay(scores_file, "%0d,%0d,%0d,%0d", id, expected, b, c);
        end
        for (int rank = 0; rank < 5; rank++) begin
            if ($isunknown(p8b.head.top5_ref[rank]) ||
                p8b.head.best_class[rank] !== int'(p8b.head.top5_ref[rank]) ||
                p8c.head.best_class[rank] !== p8b.head.best_class[rank])
                $fatal(1, "P8-B/P8-C Top-5 mismatch at rank %0d", rank+1);
            $display("TOP%0d P8-B/P8-C class=%0d", rank+1, p8b.head.best_class[rank]);
        end

        metric("layer4_0_start_to_last_read", p8b.t40.first_start, p8b.t40.last_read,
                                              p8c.t40.first_start, p8c.t40.last_read);
        metric("layer4_0_last_read_to_layer4_1_start", p8b.t40.last_read, p8b.t41.first_start,
                                                       p8c.t40.last_read, p8c.t41.first_start);
        metric("layer4_1_start_to_last_read", p8b.t41.first_start, p8b.t41.last_read,
                                              p8c.t41.first_start, p8c.t41.last_read);
        metric("layer4_1_last_read_to_head_start", p8b.t41.last_read, p8b.head_start,
                                                   p8c.t41.last_read, p8c.head_start);
        metric("head_start_to_last_logit", p8b.head_start, p8b.last_logit, p8c.head_start, p8c.last_logit);
        metric("layer4_0_start_to_last_logit", p8b.t40.first_start, p8b.last_logit,
                                               p8c.t40.first_start, p8c.last_logit);
        $fclose(scores_file);
        $fclose(cycles_file);
        $display("PASS: P8-B/P8-C P7-N layer4.0 -> layer4.1 -> GAP/FC: 1000/1000 signed INT32 logits and Top-5 match");
        $finish;
    end

    initial begin
        #(64'd2500000000); // 250 million 10 ns clocks; both paths run concurrently.
        $fatal(1, "P8-B/P8-C P7-N timeout: layer4.0 starts=%0d/%0d layer4.1 starts=%0d/%0d logit groups=%0d/%0d",
               p8b.t40.starts, p8c.t40.starts, p8b.t41.starts, p8c.t41.starts,
               p8b.groups_accepted, p8c.groups_accepted);
    end
endmodule
