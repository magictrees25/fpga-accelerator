`timescale 1ns / 1ps

// A single P7-A tile DUT runs four convolutions, without an intervening reset.
// RTL output RAM readbacks supply later convolutions and the second block's
// identity shortcut. The stem can come from a standalone fixture or the RTL chain.
module tb_fpga_system_top_p7c_layer1_chain #(
    parameter bit CHAIN_MODE=0,
    parameter bit EXTERNAL_STEM=0
);
    localparam int SIDE=56, CHANNELS=64, TILE_SIDE=8, LANES=8, PATCH_SIDE=10;
    localparam int STAGES=4, ELEMENTS=SIDE*SIDE*CHANNELS, K_LEN=3*3*CHANNELS;
    localparam int WEIGHTS=K_LEN*CHANNELS, POSITIONS=TILE_SIDE*TILE_SIDE;
    localparam int TILES_PER_SIDE=SIDE/TILE_SIDE, CHANNEL_GROUPS=CHANNELS/LANES;
    localparam int TILES_PER_STAGE=TILES_PER_SIDE*TILES_PER_SIDE*CHANNEL_GROUPS;
    localparam int JOBS=STAGES*TILES_PER_STAGE, PAIRS_PER_JOB=POSITIONS*K_LEN/2;
    localparam int PATCH_BYTES=PATCH_SIDE*PATCH_SIDE*CHANNELS;
    localparam int PAD_BYTES_PER_STAGE=141312, PAD_FEEDS_PER_STAGE=342016;

    logic clk=0;
    always #5 clk=~clk;
    logic rst_n,start,residual_en;
    logic [255:0] channel_bias,channel_multiplier;
    logic fmap_wr_en,weight_wr_en,skip_wr_en,out_rd_en;
    logic [15:0] fmap_wr_addr,weight_wr_addr,out_rd_addr;
    logic [7:0] fmap_wr_data;
    logic [63:0] weight_wr_data,skip_wr_data;
    logic [5:0] skip_wr_addr;
    logic [2:0] out_rd_lane_sel;
    logic signed [7:0] out_rd_data;
    logic out_rd_valid,out_rd_lane_valid,busy,done,any_overflow;
    fpga_system_top_p7_residual_tile dut (.*);

    logic signed [7:0] stem[0:ELEMENTS-1], weights[0:STAGES*WEIGHTS-1];
    logic signed [7:0] stem_from_dut[0:(EXTERNAL_STEM ? ELEMENTS : 1)-1];
    logic signed [31:0] biases[0:STAGES*CHANNELS-1], multipliers[0:STAGES*CHANNELS-1];
    logic signed [31:0] acc_golden[0:STAGES*ELEMENTS-1];
    logic signed [7:0] output_golden[0:STAGES*ELEMENTS-1];
    logic signed [7:0] actual[0:STAGES*ELEMENTS-1];
    bit seen[0:STAGES*ELEMENTS-1];

    int stage_idx, origin_y, origin_x, channel_base, job;
    int req_count, feed_count, clear_count, raw_count, post_count, read_count;
    int act_count, weight_count, skip_count;
    int starts_seen, dones_seen, total_pairs, total_raw, total_post, total_reads;
    int padding_loads, padding_k_elements, cross_main_bytes, cross_skip_words;
    int boundary_differences;
    int stem_samples, stem_main_bytes, stem_skip_words;
    bit checking_job, done_q, vectors_ready;
    bit chain_done;
    string data_dir;

    function automatic bit exists(input string path);
        int fd;
        fd=$fopen(path,"r");
        if (fd!=0) $fclose(fd);
        return (fd!=0);
    endfunction

    task automatic require_file(input string name);
        if (!exists({data_dir,"/",name}))
            $fatal(1,"P7-C missing data file: %s/%s",data_dir,name);
    endtask

    function automatic bit outside_image(input int y,x);
        return y<0 || y>=SIDE || x<0 || x>=SIDE;
    endfunction

    function automatic int index_hwc(input int y,x,c);
        return (y*SIDE+x)*CHANNELS+c;
    endfunction

    task automatic accept_stem_sample(input int index, input logic signed [7:0] sample);
        if (!EXTERNAL_STEM || !vectors_ready || index<0 || index>=ELEMENTS || index!=stem_samples)
            $fatal(1,"P7-C unexpected stem handoff index=%0d count=%0d",index,stem_samples);
        if ($isunknown(sample) || sample!==stem[index])
            $fatal(1,"P7-C live Stem differs from reference at HWC index=%0d",index);
        stem_from_dut[index]=sample;
        stem_samples++;
    endtask

    // producer=-1 means stem. All other producers must have been read from DUT.
    function automatic logic signed [7:0] source_at(input int producer,y,x,c);
        int elem, offset;
        if (outside_image(y,x)) return 0;
        elem=index_hwc(y,x,c);
        if (producer==-1) return EXTERNAL_STEM ? stem_from_dut[elem] : stem[elem];
        if (producer<0 || producer>=stage_idx)
            $fatal(1,"P7-C illegal activation source stage=%0d producer=%0d",stage_idx,producer);
        offset=producer*ELEMENTS+elem;
        if (!seen[offset])
            $fatal(1,"P7-C stage %0d used unread DUT data from stage %0d at HWC index %0d",stage_idx,producer,elem);
        return actual[offset];
    endfunction

    function automatic logic signed [7:0] weight_at(input int k,lane);
        return weights[stage_idx*WEIGHTS+k*CHANNELS+channel_base+lane];
    endfunction

    // Called by the three-block test only after all layer1 readbacks passed.
    function automatic logic signed [7:0] get_chain_sample(input int index);
        if (!CHAIN_MODE || !chain_done || index<0 || index>=ELEMENTS)
            $fatal(1,"P7-C layer1 output unavailable at HWC index %0d",index);
        if (!seen[(STAGES-1)*ELEMENTS+index])
            $fatal(1,"P7-C missing layer1.1 DUT readback at HWC index %0d",index);
        return actual[(STAGES-1)*ELEMENTS+index];
    endfunction

    task automatic load_job;
        int gy,gx,param_idx;
        @(negedge clk);
        if (busy || done) $fatal(1,"P7-C preload before idle");
        residual_en=(stage_idx%2==1);
        for (int lane=0; lane<LANES; lane++) begin
            param_idx=stage_idx*CHANNELS+channel_base+lane;
            channel_bias[lane*32+:32]=biases[param_idx];
            channel_multiplier[lane*32+:32]=multipliers[param_idx];
        end
        for (int y=0; y<PATCH_SIDE; y++)
            for (int x=0; x<PATCH_SIDE; x++)
                for (int c=0; c<CHANNELS; c++) begin
                    gy=origin_y+y-1; gx=origin_x+x-1;
                    @(negedge clk);
                    fmap_wr_en=1;
                    fmap_wr_addr=16'((y*PATCH_SIDE+x)*CHANNELS+c);
                    fmap_wr_data=source_at(stage_idx-1,gy,gx,c);
                end
        @(negedge clk); fmap_wr_en=0;
        for (int k=0; k<K_LEN; k++) begin
            @(negedge clk);
            weight_wr_en=1; weight_wr_addr=16'(k);
            for (int lane=0; lane<LANES; lane++)
                weight_wr_data[lane*8+:8]=weight_at(k,lane);
        end
        @(negedge clk); weight_wr_en=0;
        if (residual_en) begin
            for (int m=0; m<POSITIONS; m++) begin
                @(negedge clk);
                skip_wr_en=1; skip_wr_addr=6'(m);
                // Both shortcuts use the corresponding block input.
                for (int lane=0; lane<LANES; lane++)
                    skip_wr_data[lane*8+:8]=source_at(stage_idx-2,
                        origin_y+m/TILE_SIDE,origin_x+m%TILE_SIDE,channel_base+lane);
            end
            @(negedge clk); skip_wr_en=0;
        end
    endtask

    always @(posedge clk) if (rst_n) begin : monitor
        int m,k,ky,kx,c,gy,gx,idx;
        if ($isunknown({busy,done,any_overflow}) || any_overflow!==1'b0)
            $fatal(1,"P7-C unknown status or overflow job=%0d",job);
        if (fmap_wr_en) begin
            if (busy || act_count>=PATCH_BYTES || fmap_wr_addr!==16'(act_count))
                $fatal(1,"P7-C activation preload address job=%0d",job);
            gy=origin_y+act_count/(PATCH_SIDE*CHANNELS)-1;
            gx=origin_x+(act_count/CHANNELS)%PATCH_SIDE-1;
            if (outside_image(gy,gx)) begin
                if (fmap_wr_data!==8'd0) $fatal(1,"P7-C nonzero padding job=%0d",job);
                padding_loads++;
            end else if (EXTERNAL_STEM && stage_idx==0) begin
                if (fmap_wr_data!==source_at(-1,gy,gx,act_count%CHANNELS))
                    $fatal(1,"P7-C incorrect Stem activation at job=%0d",job);
                stem_main_bytes++;
            end else if (stage_idx==2) begin
                if (fmap_wr_data!==source_at(1,gy,gx,act_count%CHANNELS))
                    $fatal(1,"P7-C incorrect cross-block activation at job=%0d",job);
                cross_main_bytes++;
            end
            act_count++;
        end
        if (weight_wr_en) begin
            if (busy || weight_count>=K_LEN || weight_wr_addr!==16'(weight_count))
                $fatal(1,"P7-C weight preload address job=%0d",job);
            weight_count++;
        end
        if (skip_wr_en) begin
            if (busy || stage_idx%2!=1 || skip_count>=POSITIONS || skip_wr_addr!==6'(skip_count))
                $fatal(1,"P7-C skip preload address job=%0d",job);
            if (EXTERNAL_STEM && stage_idx==1) begin
                for (int lane=0; lane<LANES; lane++)
                    if (skip_wr_data[lane*8+:8]!==source_at(-1,origin_y+skip_count/TILE_SIDE,
                        origin_x+skip_count%TILE_SIDE,channel_base+lane))
                        $fatal(1,"P7-C incorrect Stem shortcut at job=%0d",job);
                stem_skip_words++;
            end
            if (stage_idx==3) cross_skip_words++;
            skip_count++;
        end
        if (start) begin
            if (!checking_job || !dut.accepted_start || act_count!=PATCH_BYTES || weight_count!=K_LEN ||
                skip_count!=((stage_idx%2==1) ? POSITIONS : 0))
                $fatal(1,"P7-C illegal start or incomplete preload job=%0d",job);
            starts_seen++;
        end
        if (done) begin
            if (done_q || !checking_job || raw_count!=POSITIONS || post_count!=POSITIONS)
                $fatal(1,"P7-C early, duplicate or unsolicited done job=%0d",job);
            dones_seen++;
        end
        done_q=done;

        if (dut.u_compute.clear_acc) clear_count++;
        if (dut.u_compute.pair_req_en) begin
            m=req_count/(K_LEN/2); k=(req_count%(K_LEN/2))*2;
            if (!checking_job || req_count>=PAIRS_PER_JOB || dut.u_compute.m_addr!==16'(m) ||
                dut.u_compute.fetch_k_base!==16'(k) ||
                dut.u_compute.u_weight_shared.bank_rd_en!==2'b11 ||
                dut.u_compute.u_weight_shared.bank_rd_addr[0]!==16'(k/2) ||
                dut.u_compute.u_weight_shared.bank_rd_addr[1]!==16'(k/2))
                $fatal(1,"P7-C K request mismatch job=%0d pair=%0d",job,req_count);
            req_count++;
        end
        if (dut.u_compute.feed_valid) begin
            m=feed_count/(K_LEN/2); k=(feed_count%(K_LEN/2))*2;
            if (!checking_job || feed_count>=PAIRS_PER_JOB || dut.u_compute.m_addr!==16'(m) ||
                dut.u_compute.k_base!==16'(k) || dut.u_compute.act_rsp_valid!==2'b11 ||
                dut.u_compute.wgt_rsp_valid!==2'b11)
                $fatal(1,"P7-C FEED metadata job=%0d pair=%0d",job,feed_count);
            for (int p=0; p<2; p++) begin
                ky=((k+p)/CHANNELS)/3; kx=((k+p)/CHANNELS)%3; c=(k+p)%CHANNELS;
                gy=origin_y+m/TILE_SIDE+ky-1; gx=origin_x+m%TILE_SIDE+kx-1;
                if (dut.u_compute.act_pair_packed[p*8+:8]!==source_at(stage_idx-1,gy,gx,c))
                    $fatal(1,"P7-C FEED activation mismatch job=%0d M=%0d K=%0d",job,m,k+p);
                if (outside_image(gy,gx)) padding_k_elements++;
                for (int lane=0; lane<LANES; lane++)
                    if (dut.u_compute.wgt_pair_packed[(p*LANES+lane)*8+:8]!==weight_at(k+p,lane))
                        $fatal(1,"P7-C FEED weight mismatch job=%0d K=%0d lane=%0d",job,k+p,lane);
            end
            feed_count++; total_pairs++;
        end

        if (dut.raw_valid) begin
            m=raw_count;
            if (!checking_job || m>=POSITIONS || dut.raw_addr!==16'(m) || dut.raw_mask!==8'hff)
                $fatal(1,"P7-C raw write address/mask job=%0d",job);
            for (int lane=0; lane<LANES; lane++) begin
                gy=origin_y+m/TILE_SIDE; gx=origin_x+m%TILE_SIDE; c=channel_base+lane;
                idx=stage_idx*ELEMENTS+index_hwc(gy,gx,c);
                if (dut.raw_data[lane*32+:32]!==acc_golden[idx])
                    $fatal(1,"P7-C INT32 mismatch stage=%0d y=%0d x=%0d c=%0d got=%0d want=%0d",
                           stage_idx,gy,gx,c,$signed(dut.raw_data[lane*32+:32]),acc_golden[idx]);
                if (stage_idx%2==1 && dut.skip_word[lane*8+:8]!==source_at(stage_idx-2,gy,gx,c))
                    $fatal(1,"P7-C identity skip mismatch stage=%0d y=%0d x=%0d c=%0d",stage_idx,gy,gx,c);
            end
            raw_count++; total_raw++;
        end
        if (dut.quant_valid[0]) begin
            m=post_count;
            if (!checking_job || m>=POSITIONS || dut.addr_q2!==16'(m) ||
                dut.mask_q2!==8'hff || dut.quant_valid!==8'hff)
                $fatal(1,"P7-C quant write address/mask job=%0d",job);
            for (int lane=0; lane<LANES; lane++) begin
                idx=stage_idx*ELEMENTS+index_hwc(origin_y+m/TILE_SIDE,origin_x+m%TILE_SIDE,channel_base+lane);
                if (dut.quant_data[lane*8+:8]!==output_golden[idx])
                    $fatal(1,"P7-C requant mismatch stage=%0d idx=%0d got=%0d want=%0d",
                           stage_idx,idx,$signed(dut.quant_data[lane*8+:8]),output_golden[idx]);
            end
            post_count++; total_post++;
        end
    end

    task automatic read_and_stitch;
        int elem,offset;
        for (int m=0; m<POSITIONS; m++)
            for (int lane=0; lane<LANES; lane++) begin
                @(negedge clk);
                out_rd_en=1; out_rd_addr=16'(m); out_rd_lane_sel=3'(lane);
                @(posedge clk); #2;
                elem=index_hwc(origin_y+m/TILE_SIDE,origin_x+m%TILE_SIDE,channel_base+lane);
                offset=stage_idx*ELEMENTS+elem;
                if (out_rd_valid!==1'b1 || out_rd_lane_valid!==1'b1 || out_rd_data!==output_golden[offset])
                    $fatal(1,"P7-C synchronous readback mismatch stage=%0d idx=%0d got=%0d want=%0d",
                           stage_idx,elem,out_rd_data,output_golden[offset]);
                if (seen[offset]) $fatal(1,"P7-C duplicate output stage=%0d idx=%0d",stage_idx,elem);
                actual[offset]=out_rd_data;
                seen[offset]=1;
                if (stage_idx==1 &&
                    out_rd_data!==(EXTERNAL_STEM ? stem_from_dut[elem] : stem[elem])) boundary_differences++;
                read_count++; total_reads++;
            end
        @(negedge clk); out_rd_en=0;
        @(posedge clk); #2;
        if (out_rd_valid!==1'b0) $fatal(1,"P7-C stale readback valid");
    endtask

    task automatic run_tile;
        int waited;
        req_count=0; feed_count=0; clear_count=0; raw_count=0; post_count=0; read_count=0;
        act_count=0; weight_count=0; skip_count=0;
        load_job();
        @(negedge clk); checking_job=1; start=1;
        @(negedge clk); start=0;
        channel_bias='x; channel_multiplier='x; residual_en=~residual_en;
        waited=0;
        while (done!==1'b1 && waited<40000) begin
            @(posedge clk); #2;
            waited++;
        end
        if (done!==1'b1) $fatal(1,"P7-C tile timeout stage=%0d job=%0d",stage_idx,job);
        read_and_stitch();
        if (req_count!=PAIRS_PER_JOB || feed_count!=PAIRS_PER_JOB || clear_count!=POSITIONS ||
            raw_count!=POSITIONS || post_count!=POSITIONS || read_count!=POSITIONS*LANES || dones_seen!=job+1)
            $fatal(1,"P7-C tile counters stage=%0d job=%0d req=%0d feed=%0d clear=%0d raw=%0d post=%0d read=%0d",
                   stage_idx,job,req_count,feed_count,clear_count,raw_count,post_count,read_count);
        @(negedge clk); checking_job=0; job++;
    endtask

    task automatic load_vectors;
        if (EXTERNAL_STEM) begin
            if (!$value$plusargs("P7K_LAYER1_DATA_DIR=%s",data_dir)) begin
                data_dir="../../../../../reference/p7k_stem_layer1";
                if (!exists({data_dir,"/input.mem"})) data_dir="reference/p7k_stem_layer1";
            end
        end else if (!$value$plusargs("P7C_DATA_DIR=%s",data_dir)) begin
            data_dir="reference/p7c_layer1_chain";
            if (!exists({data_dir,"/input.mem"})) data_dir="../../../../../reference/p7c_layer1_chain";
        end
        require_file("input.mem"); require_file("weights.mem"); require_file("biases.mem");
        require_file("multipliers.mem"); require_file("acc.mem"); require_file("output.mem");
        $readmemh({data_dir,"/input.mem"},stem);
        $readmemh({data_dir,"/weights.mem"},weights);
        $readmemh({data_dir,"/biases.mem"},biases);
        $readmemh({data_dir,"/multipliers.mem"},multipliers);
        $readmemh({data_dir,"/acc.mem"},acc_golden);
        $readmemh({data_dir,"/output.mem"},output_golden);
        for (int i=0; i<ELEMENTS; i++)
            if ($isunknown(stem[i]) || stem[i]<0) $fatal(1,"P7-C missing/invalid stem index=%0d",i);
        for (int i=0; i<STAGES*ELEMENTS; i++)
            if ($isunknown({acc_golden[i],output_golden[i]}) || output_golden[i]<0)
                $fatal(1,"P7-C missing/invalid Golden index=%0d",i);
        for (int i=0; i<STAGES*WEIGHTS; i++)
            if ($isunknown(weights[i])) $fatal(1,"P7-C missing weight index=%0d",i);
        for (int i=0; i<STAGES*CHANNELS; i++)
            if ($isunknown({biases[i],multipliers[i]}) || multipliers[i]<=0)
                $fatal(1,"P7-C missing/invalid quantization parameter index=%0d",i);
        vectors_ready=1;
    endtask

    initial begin : stimulus
        rst_n=0; start=0; residual_en=0; channel_bias=0; channel_multiplier=0;
        fmap_wr_en=0; weight_wr_en=0; skip_wr_en=0; out_rd_en=0;
        fmap_wr_addr=0; fmap_wr_data=0; weight_wr_addr=0; weight_wr_data=0;
        skip_wr_addr=0; skip_wr_data=0; out_rd_addr=0; out_rd_lane_sel=0;
        stage_idx=0; origin_y=0; origin_x=0; channel_base=0; job=0;
        starts_seen=0; dones_seen=0; total_pairs=0; total_raw=0; total_post=0; total_reads=0;
        padding_loads=0; padding_k_elements=0; cross_main_bytes=0; cross_skip_words=0;
        stem_samples=0; stem_main_bytes=0; stem_skip_words=0;
        checking_job=0; done_q=0; boundary_differences=0; chain_done=0; vectors_ready=0;
        load_vectors();
        $display("INFO: P7-C layer1.0 -> layer1.1 using one DUT, data=%s",data_dir);
        if (EXTERNAL_STEM) begin
            $display("INFO: P7-C waiting for %0d live Stem samples",ELEMENTS);
            wait (stem_samples==ELEMENTS);
        end
        repeat (4) @(negedge clk);
        rst_n=1;
        for (stage_idx=0; stage_idx<STAGES; stage_idx++) begin
            for (int ty=0; ty<TILES_PER_SIDE; ty++)
                for (int tx=0; tx<TILES_PER_SIDE; tx++)
                    for (int nt=0; nt<CHANNEL_GROUPS; nt++) begin
                        origin_y=ty*TILE_SIDE; origin_x=tx*TILE_SIDE; channel_base=nt*LANES;
                        run_tile();
                        if (CHAIN_MODE && job%98==0 && job%TILES_PER_STAGE!=0)
                            $display("INFO: P7-C layer1.%0d.conv%0d checked %0d/%0d Tiles",
                                     stage_idx/2,stage_idx%2+1,job%TILES_PER_STAGE,TILES_PER_STAGE);
                    end
            for (int i=0; i<ELEMENTS; i++)
                if (!seen[stage_idx*ELEMENTS+i] || actual[stage_idx*ELEMENTS+i]!==output_golden[stage_idx*ELEMENTS+i])
                    $fatal(1,"P7-C incomplete global tensor stage=%0d index=%0d",stage_idx,i);
            $display("LAYER PASS: P7-C layer1.%0d.conv%0d %0d Tiles, %0d INT32 + %0d INT8 readbacks",
                     stage_idx/2,stage_idx%2+1,TILES_PER_STAGE,ELEMENTS,ELEMENTS);
        end
        if (job!=JOBS || starts_seen!=JOBS || dones_seen!=JOBS || total_pairs!=JOBS*PAIRS_PER_JOB ||
            total_raw!=JOBS*POSITIONS || total_post!=JOBS*POSITIONS || total_reads!=STAGES*ELEMENTS ||
            padding_loads!=STAGES*PAD_BYTES_PER_STAGE || padding_k_elements!=STAGES*PAD_FEEDS_PER_STAGE ||
            cross_main_bytes!=TILES_PER_STAGE*PATCH_BYTES-PAD_BYTES_PER_STAGE ||
            cross_skip_words!=TILES_PER_STAGE*POSITIONS || boundary_differences==0)
            $fatal(1,"P7-C incomplete chain coverage (main bytes=%0d skip words=%0d padding=%0d/%0d)",
                   cross_main_bytes,cross_skip_words,padding_loads,padding_k_elements);
        $display("INFO: layer1.1 consumed %0d non-padding main bytes and %0d skip words from layer1.0 DUT readback",
                 cross_main_bytes,cross_skip_words);
        $display("INFO: %0d FEED pairs, %0d INT32 accumulators and %0d INT8 lane readbacks",
                 total_pairs,total_raw*LANES,total_reads);
        if (EXTERNAL_STEM) begin
            if (stem_samples!=ELEMENTS || stem_main_bytes!=TILES_PER_STAGE*PATCH_BYTES-PAD_BYTES_PER_STAGE ||
                stem_skip_words!=TILES_PER_STAGE*POSITIONS)
                $fatal(1,"P7-C incomplete Stem handoff coverage");
            $display("INFO: layer1.0 consumed %0d non-padding main bytes and %0d identity shortcut words from Stem DUT",
                     stem_main_bytes,stem_skip_words);
        end
        if (CHAIN_MODE) begin
            $display("INFO: P7-C first two blocks complete. Layer1.1 DUT readback ready for layer2.0.");
            chain_done=1;
        end else begin
            $display("PASS: P7-C RESNET18 layer1.0 -> layer1.1, %0d Tiles, %0d/%0d final INT8 outputs correct",
                     JOBS,ELEMENTS,ELEMENTS);
            $finish;
        end
    end
    initial begin
        if (EXTERNAL_STEM) wait (stem_samples==ELEMENTS);
        #1_000_000_000;
        if (!chain_done) $fatal(1,"P7-C layer1 timeout");
    end
endmodule
