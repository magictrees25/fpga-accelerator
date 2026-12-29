`timescale 1ns / 1ps

module p8de_p7n_p8e_block;
    import p8d_layer41_block_fixture::*;

    logic clk = 0, rst_n = 0;
    always #(CLOCK_PERIOD/2) clk = ~clk;
    p8e_layer41_block_path block41 (.clk(clk), .rst_n(rst_n));

    int chain_samples = 0, valid_reads = 0, tail_reads = 0;
    bit vectors_ready = 0, chain_done = 0;
    bit captured [0:PLANE-1];
    logic signed [7:0] final_hwc [0:PLANE-1];

    task automatic accept_chain_sample(input int index, input logic signed [7:0] sample);
        if (!vectors_ready || rst_n || index < 0 || index >= PLANE || index != chain_samples)
            $fatal(1,"P8-E P7-N bad layer4.0 handoff index=%0d received=%0d",index,chain_samples);
        if ($isunknown(sample) || sample !== p8d_layer41_conv1_8tiles_fixture::input_q[index])
            $fatal(1,"P8-E P7-N layer4.0 differs from reference at HWC index %0d",index);
        // The common sender has already loaded this live byte into the block's
        // original-input buffer, which both paths use for the identity shortcut.
        if (sample !== input_q[index])
            $fatal(1,"P8-E P7-N identity shortcut differs from live input at HWC index %0d",index);
        p8d_layer41_conv1_8tiles_fixture::input_q[index] = sample;
        chain_samples++;
    endtask

    function automatic logic signed [7:0] get_chain_sample(input int index);
        if (!chain_done || index < 0 || index >= PLANE)
            $fatal(1,"P8-E P7-N layer4.1 readback unavailable at HWC index %0d",index);
        if (!captured[index])
            $fatal(1,"P8-E P7-N missing layer4.1 readback at HWC index %0d",index);
        return final_hwc[index];
    endfunction

    always @(posedge clk) begin : capture_conv2
        tile_t tile_info;
        int m, lane, idx;
        if (rst_n && block41.conv2.out_rd_en) begin
            if ($isunknown({block41.conv2.out_rd_addr,block41.conv2.out_rd_lane_sel}) ||
                block41.conv2.out_rd_addr >= POSITIONS || chain_done)
                $fatal(1,"P8-E P7-N invalid or extra conv2 readback");
            tile_info = block41.conv2.active_tile;
            m = int'(block41.conv2.out_rd_addr);
            lane = int'(block41.conv2.out_rd_lane_sel);
            #1;
            if (block41.conv2.out_rd_valid !== 1'b1 || block41.conv2.out_rd_lane_valid !== 1'b1 ||
                $isunknown(block41.conv2.out_rd_data))
                $fatal(1,"P8-E P7-N missing synchronous conv2 result M=%0d lane=%0d",m,lane);
            if (valid_m(tile_info,m)) begin
                idx = output_idx(tile_info,m,lane);
                if (captured[idx]) $fatal(1,"P8-E P7-N duplicate layer4.1 HWC index %0d",idx);
                captured[idx] = 1;
                final_hwc[idx] = block41.conv2.out_rd_data[7:0];
                valid_reads++;
            end else tail_reads++;
        end
    end

    initial begin : run_chain
        string dir;
        block_timing_t timing;
        if (!$value$plusargs("P7N_LAYER41_DATA_DIR=%s",dir))
            dir = "reference/p7n_layer4_head/layer4_1";
        p8d_layer41_conv1_8tiles_fixture::load_vectors(dir);
        vectors_ready = 1;
        wait (chain_samples == PLANE);
        repeat (4) @(negedge clk);
        rst_n = 1;
        block41.run_block(timing);
        if (valid_reads != PLANE || tail_reads != SYNC_READS-PLANE ||
            block41.conv1.completed_tiles + block41.conv2.completed_tiles != BLOCK_TILES ||
            timing.block_elapsed == 0)
            $fatal(1,"P8-E P7-N incomplete block valid=%0d tail=%0d",valid_reads,tail_reads);
        $display("BLOCK P8-E P7-N tiles=%0d valid_INT8=%0d tail_reads=%0d",BLOCK_TILES,valid_reads,tail_reads);
        chain_done = 1;
    end
endmodule


module tb_fpga_system_top_p8de_p7n_layer4_head #(
    parameter bit EXTERNAL_LAYER31 = 0
);
    localparam int INPUTS = 14*14*256, FMAP = 7*7*512, CLASSES = 1000;
    localparam int CONV_TILES = 256, BLOCK40_TILES = 3*CONV_TILES, READS_PER_TILE = 16*8;
    localparam time CLOCK_PERIOD = 10ns;
    localparam string SUITE_NAME = EXTERNAL_LAYER31 ? "P7-O" : "P7-N";
    localparam string LOGITS_CSV = "p8de_p7n_logits.csv", CYCLES_CSV = "p8de_p7n_cycles.csv";

    tb_fpga_system_top_p8c_layer4_0_block #(.CHAIN_MODE(1)) layer40();
    p8cd_p7n_p8d_block layer41_d();
    p8de_p7n_p8e_block layer41_e();
    p8cd_p7n_head head_d();
    p8cd_p7n_head head_e();

    p8bc_p7n_block_timer #(.TILES(BLOCK40_TILES)) t40 (
        .clk(layer40.clk), .rst_n(layer40.rst_n), .start(layer40.start),
        .busy(layer40.busy), .done(layer40.done), .out_rd_en(layer40.out_rd_en),
        .out_rd_addr(layer40.out_rd_addr), .out_rd_lane_sel(layer40.out_rd_lane_sel)
    );

    wire vectors_ready = layer40.vectors_ready && layer41_d.vectors_ready && layer41_e.vectors_ready &&
                         head_d.head.vectors_ready && head_e.head.vectors_ready;

    task automatic accept_layer31_sample(input int index, input logic signed [7:0] sample);
        if (!EXTERNAL_LAYER31 || !vectors_ready)
            $fatal(1,"P7-O unexpected external layer3.1 input index=%0d",index);
        layer40.accept_chain_sample(index,sample);
    endtask

    task automatic replay_capture;
        string path, tag;
        int fd, fields, h, w, c, samples;
        logic [31:0] word;
        if (!$value$plusargs("P7M_LAYER3_CAPTURE=%s",path))
            path = "fpga_ai_accelerator/p7m_layer3_1_dut.txt";
        fd = $fopen(path,"r");
        if (!fd) $fatal(1,"Cannot open P7-M layer3.1 capture %s",path);
        fields = $fscanf(fd,"%s %d %d %d",tag,h,w,c);
        if (fields != 4 || tag != "P7M_LAYER3_1_DUT_HWC" || h != 14 || w != 14 || c != 256)
            $fatal(1,"Invalid P7-M header in %s",path);
        for (int i = 0; i < INPUTS; i++) begin
            fields = $fscanf(fd,"%h",word);
            if (fields != 1 || $isunknown(word) || word > 127)
                $fatal(1,"Invalid P7-M capture at HWC index %0d in %s",i,path);
            layer40.accept_chain_sample(i,$signed(word[7:0]));
        end
        fields = $fscanf(fd,"%s %d",tag,samples);
        if (fields != 2 || tag != "END_P7M_DUT" || samples != INPUTS)
            $fatal(1,"Invalid P7-M footer in %s",path);
        if ($fscanf(fd,"%s",tag) == 1) $fatal(1,"Trailing P7-M data in %s",path);
        $fclose(fd);
        $display("INPUT P8-D/P8-E P7-N: %0d layer3.1 DUT bytes from %s",INPUTS,path);
    endtask

    initial begin : drive_common_block
        logic signed [7:0] sample;
        wait (vectors_ready);
        if (!EXTERNAL_LAYER31) replay_capture();
        wait (layer40.chain_done);
        if (layer40.chain_samples != INPUTS || t40.starts != BLOCK40_TILES ||
            t40.reads != BLOCK40_TILES*READS_PER_TILE)
            $fatal(1,"P8-D/P8-E P7-N incomplete shared layer4.0");
        for (int i = 0; i < FMAP; i++) begin
            sample = layer40.get_chain_sample(i);
            // D first writes the shared live identity buffer used by both conv2 stages.
            layer41_d.accept_chain_sample(i,sample);
            layer41_e.accept_chain_sample(i,sample);
        end
        $display("HANDOFF P8-D/P8-E %s shared layer4.0 -> layer4.1: %0d live HWC bytes each",SUITE_NAME,FMAP);
    end

    initial begin : drive_p8d_head
        wait (layer41_d.chain_done);
        for (int i = 0; i < FMAP; i++)
            head_d.head.accept_chain_sample(i,layer41_d.get_chain_sample(i));
        $display("HANDOFF P8-D %s layer4.1 -> GAP/FC: %0d live HWC bytes",SUITE_NAME,head_d.head.chain_samples);
    end

    initial begin : drive_p8e_head
        wait (layer41_e.chain_done);
        for (int i = 0; i < FMAP; i++)
            head_e.head.accept_chain_sample(i,layer41_e.get_chain_sample(i));
        $display("HANDOFF P8-E %s layer4.1 -> GAP/FC: %0d live HWC bytes",SUITE_NAME,head_e.head.chain_samples);
    end

    function automatic longint cycles(input time first_edge, last_edge);
        if (first_edge == 0 || last_edge <= first_edge || (last_edge-first_edge)%CLOCK_PERIOD != 0)
            $fatal(1,"Invalid P7-N 10 ns interval %0t -> %0t",first_edge,last_edge);
        return longint'((last_edge-first_edge)/CLOCK_PERIOD);
    endfunction

    task automatic metric(input int fd, input string name, input time d0, d1, e0, e1);
        longint d, e;
        d = cycles(d0,d1);
        e = cycles(e0,e1);
        // The full-network caller records E timing separately.
        if (fd != 0) $fdisplay(fd,"%s,%0d,%0d,%0d,%0.6f",name,d,e,d-e,100.0*(d-e)/d);
        $display("PERF P8-D/P8-E %s %s P8D=%0d P8E=%0d cycles_saved=%0d reduction_pct=%0.4f",
                 SUITE_NAME,name,d,e,d-e,100.0*(d-e)/d);
    endtask

    task automatic check_scores(input int logits_fd);
        logic signed [31:0] expected, d, e;
        wait (head_d.head.chain_done && head_e.head.chain_done);
        head_d.check_complete();
        head_e.check_complete();
        for (int i = 0; i < FMAP; i++)
            if (layer41_d.get_chain_sample(i) !== layer41_e.get_chain_sample(i))
                $fatal(1,"P8-D/P8-E layer4.1 outputs differ at HWC index %0d",i);
        for (int id = 0; id < CLASSES; id++) begin
            expected = head_d.head.logits_ref[id];
            d = head_d.head.get_chain_logit(id);
            e = head_e.head.get_chain_logit(id);
            if ($isunknown({expected,d,e}) || d !== expected || e !== expected)
                $fatal(1,"P7-N class %0d reference=%0d P8D=%0d P8E=%0d",id,expected,d,e);
            if (EXTERNAL_LAYER31)
                $fdisplay(logits_fd,"%0d,%0d,%0d",id,expected,e);
            else
                $fdisplay(logits_fd,"%0d,%0d,%0d,%0d",id,expected,d,e);
        end
        for (int rank = 0; rank < 5; rank++) begin
            if ($isunknown(head_d.head.top5_ref[rank]) ||
                head_d.head.best_class[rank] !== int'(head_d.head.top5_ref[rank]) ||
                head_e.head.best_class[rank] !== head_d.head.best_class[rank] ||
                head_e.head.best_score[rank] !== head_d.head.best_score[rank])
                $fatal(1,"P8-D/P8-E Top-5 mismatch at rank %0d",rank+1);
            $display("TOP%0d P8-D/P8-E class=%0d logit=%0d",rank+1,
                     head_d.head.best_class[rank],head_d.head.best_score[rank]);
        end
    endtask

    task automatic report_tail_cycles(input int cycles_fd);
        time d1s, d1r, d2s, d2r, e1s, e1r, e2s, e2r;
        longint saved_conv1, saved_total;
        d1s = layer41_d.block41.conv1.first_start_edge;
        d1r = layer41_d.block41.conv1.last_readback_edge;
        d2s = layer41_d.block41.conv2.first_start_edge;
        d2r = layer41_d.block41.conv2.last_readback_edge;
        e1s = layer41_e.block41.conv1.first_start_edge;
        e1r = layer41_e.block41.conv1.last_readback_edge;
        e2s = layer41_e.block41.conv2.first_start_edge;
        e2r = layer41_e.block41.conv2.last_readback_edge;
        metric(cycles_fd,"layer4_0_start_to_last_read",t40.first_start,t40.last_read,t40.first_start,t40.last_read);
        metric(cycles_fd,"layer4_0_last_read_to_layer4_1_start",t40.last_read,d1s,t40.last_read,e1s);
        metric(cycles_fd,"layer4_1_conv1_start_to_last_read",d1s,d1r,e1s,e1r);
        metric(cycles_fd,"layer4_1_conv1_last_read_to_conv2_start",d1r,d2s,e1r,e2s);
        metric(cycles_fd,"layer4_1_conv2_start_to_last_read",d2s,d2r,e2s,e2r);
        metric(cycles_fd,"layer4_1_start_to_last_read",d1s,d2r,e1s,e2r);
        metric(cycles_fd,"layer4_1_last_read_to_head_start",d2r,head_d.first_start,e2r,head_e.first_start);
        metric(cycles_fd,"head_start_to_last_gap_write",head_d.first_start,head_d.last_gap_write,
               head_e.first_start,head_e.last_gap_write);
        metric(cycles_fd,"last_gap_write_to_last_logit",head_d.last_gap_write,head_d.last_logit,
               head_e.last_gap_write,head_e.last_logit);
        metric(cycles_fd,"head_start_to_last_logit",head_d.first_start,head_d.last_logit,
               head_e.first_start,head_e.last_logit);
        metric(cycles_fd,"layer4_0_start_to_last_logit",t40.first_start,head_d.last_logit,t40.first_start,head_e.last_logit);
        saved_conv1 = cycles(d1s,d1r)-cycles(e1s,e1r);
        saved_total = cycles(t40.first_start,head_d.last_logit)-cycles(t40.first_start,head_e.last_logit);
        if (saved_conv1 != 9_437_184 || saved_total != saved_conv1 ||
            cycles(t40.last_read,d1s) != cycles(t40.last_read,e1s) ||
            cycles(d1r,d2s) != cycles(e1r,e2s) || cycles(d2s,d2r) != cycles(e2s,e2r) ||
            cycles(d2r,head_d.first_start) != cycles(e2r,head_e.first_start) ||
            cycles(head_d.first_start,head_d.last_gap_write) != cycles(head_e.first_start,head_e.last_gap_write) ||
            cycles(head_d.last_gap_write,head_d.last_logit) != cycles(head_e.last_gap_write,head_e.last_logit))
            $fatal(1,"P8-D/P8-E %s timing mismatch conv1_saved=%0d total_saved=%0d",SUITE_NAME,saved_conv1,saved_total);
    endtask

    if (!EXTERNAL_LAYER31) begin : g_standalone
        initial begin : compare_paths
            int logits_fd, cycles_fd;
            logits_fd = $fopen(LOGITS_CSV,"w");
            cycles_fd = $fopen(CYCLES_CSV,"w");
            if (!logits_fd || !cycles_fd) $fatal(1,"Cannot open P8-D/P8-E P7-N CSVs");
            $fdisplay(logits_fd,"class_id,reference_int32,p8d_int32,p8e_int32");
            $fdisplay(cycles_fd,"metric,p8d_cycles,p8e_cycles,cycles_saved,reduction_pct");
            check_scores(logits_fd);
            report_tail_cycles(cycles_fd);
            $fclose(logits_fd);
            $fclose(cycles_fd);
            $display("PASS: P8-D/P8-E P7-N layer4.0 -> layer4.1 -> GAP/FC: 1000/1000 signed INT32 logits and Top-5 match");
            $finish;
        end

        initial begin
            #(64'd2500000000); // 250 million 10 ns clocks.
            $fatal(1,"P8-D/P8-E P7-N timeout layer4.0 starts=%0d D tiles=%0d/%0d E tiles=%0d/%0d groups=%0d/%0d",
                   t40.starts,layer41_d.block41.conv1.completed_tiles,layer41_d.block41.conv2.completed_tiles,
                   layer41_e.block41.conv1.completed_tiles,layer41_e.block41.conv2.completed_tiles,
                   head_d.groups_accepted,head_e.groups_accepted);
        end
    end
endmodule
