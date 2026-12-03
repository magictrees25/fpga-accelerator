`timescale 1ns / 1ps

// The block accepts a standalone fixture or upstream DUT samples. Conv2
// uses actual conv1 and signed shortcut readbacks.
module tb_fpga_system_top_p7g_layer4_0_block #(
    parameter bit SMOKE_ONLY=0,
    parameter bit CHAIN_MODE=0,
    parameter bit PIPELINED_POST=0
);
    localparam int INPUT_SIDE=14, SIDE=7, INPUT_C=256, OUTPUT_C=512;
    localparam int TILE=4, POSITIONS=TILE*TILE, LANES=8, GROUPS=OUTPUT_C/LANES;
    localparam int TILE_ROWS=(SIDE+TILE-1)/TILE;
    localparam int INPUTS=INPUT_SIDE*INPUT_SIDE*INPUT_C, OUTPUTS=SIDE*SIDE*OUTPUT_C;
    localparam int W0=INPUT_C*OUTPUT_C, W1=9*INPUT_C*OUTPUT_C, W2=9*OUTPUT_C*OUTPUT_C;
    localparam int FINAL_OUTPUTS=SMOKE_ONLY ? 200 : OUTPUTS;
    localparam int ALL_JOBS=SMOKE_ONLY ? 260 : 768;
    localparam int ALL_SEGMENTS=SMOKE_ONLY ? 16768 : 65536;
    localparam int ALL_FEEDS=SMOKE_ONLY ? 4796416 : 14680064;
    localparam int VALID_READS=SMOKE_ONLY ? 25488 : 75264;
    localparam int TAIL_READS=SMOKE_ONLY ? 7792 : 23040;
    localparam int PAD_INPUTS=SMOKE_ONLY ? 692224 : 3293184;
    localparam int TAIL_INPUTS=SMOKE_ONLY ? 2245888 : 6881280;

    logic clk=0;
    always #5 clk=~clk;
    logic rst_n,start,load_req,load_done;
    logic [1:0] cfg_mode;
    logic [2:0] load_c_tile;
    logic [3:0] load_m_addr,skip_wr_addr;
    logic [255:0] channel_bias,channel_multiplier,skip_wr_data;
    logic fmap_wr_en,weight_wr_en,skip_wr_en,out_rd_en;
    logic [15:0] fmap_wr_addr,weight_wr_addr,out_rd_addr;
    logic [7:0] fmap_wr_data;
    logic [63:0] weight_wr_data;
    logic [2:0] out_rd_lane_sel;
    logic signed [31:0] out_rd_data;
    logic out_rd_valid,out_rd_lane_valid,busy,done,any_overflow;
    fpga_system_top_p7g_layer4_0_tile #(.PIPELINED_POST(PIPELINED_POST)) dut (.*);

    logic signed [7:0] input_q[0:INPUTS-1], mid_actual[0:OUTPUTS-1];
    logic signed [7:0] weight0[0:W0-1],weight1[0:W1-1],weight2[0:W2-1];
    logic signed [7:0] chain_input[0:(CHAIN_MODE ? INPUTS : 1)-1];
    logic signed [7:0] final_actual[0:(CHAIN_MODE ? OUTPUTS : 1)-1];
    logic signed [31:0] biases[0:3*OUTPUT_C-1], multipliers[0:3*OUTPUT_C-1], tail_post[0:3*OUTPUT_C-1];
    logic signed [31:0] prefix[0:13*OUTPUTS-1], accum[0:3*OUTPUTS-1], golden[0:3*OUTPUTS-1];
    logic signed [31:0] shortcut_actual[0:OUTPUTS-1];
    bit seen[0:3*OUTPUTS-1];

    int mode,k_len,chunks,origin_y,origin_x,channel_base,job;
    int segments,reqs,feeds,act_loads,wgt_loads,acks,clears,raw_writes,post_writes,reads;
    int starts_seen,dones_seen,total_feeds,total_pad,total_tail_inputs,total_valid,total_tail_reads;
    int phase_valid[0:2],negative_shortcuts,total_segments,total_post_writes;
    bit running,done_q,chain_done,vectors_ready;
    int chain_samples;
    string data_dir;

    function automatic bit exists(input string path);
        int fd;
        fd=$fopen(path,"r");
        if(fd!=0) $fclose(fd);
        return fd!=0;
    endfunction

    task automatic accept_chain_sample(input int index, input logic signed [7:0] sample);
        if (!CHAIN_MODE || !vectors_ready || index<0 || index>=INPUTS || index!=chain_samples)
            $fatal(1,"P7-G unexpected handoff index=%0d received=%0d",index,chain_samples);
        if ($isunknown(sample) || sample!==input_q[index])
            $fatal(1,"P7-G actual input differs from reference at HWC index %0d",index);
        chain_input[index]=sample;
        chain_samples++;
    endtask

    function automatic logic signed [7:0] block_input(input int index);
        return CHAIN_MODE ? chain_input[index] : input_q[index];
    endfunction

    function automatic logic signed [7:0] get_chain_sample(input int index);
        if (!CHAIN_MODE || !chain_done || index<0 || index>=OUTPUTS)
            $fatal(1,"P7-G layer4.0 DUT readback unavailable at index %0d",index);
        if (!seen[2*OUTPUTS+index])
            $fatal(1,"P7-G missing layer4.0 DUT readback at index %0d",index);
        return final_actual[index];
    endfunction

    function automatic bit selected(input int which,ty,tx,ng);
        if(!SMOKE_ONLY) return 1;
        // Both corner halos together touch all four conv1 tiles.
        if(which==1) return 1;
        return (ty==0 && tx==0 && ng==0) || (ty==TILE_ROWS-1 && tx==TILE_ROWS-1 && ng==GROUPS-1);
    endfunction

    function automatic bit valid_m(input int m);
        return origin_y+m/TILE<SIDE && origin_x+m%TILE<SIDE;
    endfunction

    // Called only when valid_m(m) is true.
    function automatic int output_index(input int m,n);
        return ((origin_y+m/TILE)*SIDE+origin_x+m%TILE)*OUTPUT_C+channel_base+n;
    endfunction

    function automatic int source_index(input int m,ct,k);
        int y,x,span,channels;
        if(!valid_m(m)) return -1;
        y=origin_y+m/TILE;
        x=origin_x+m%TILE;
        if(mode!=2) begin y=2*y; x=2*x; end
        if(mode!=0) begin y=y+k/192-1; x=x+(k/64)%3-1; end
        span=mode==2 ? SIDE : INPUT_SIDE;
        channels=mode==2 ? OUTPUT_C : INPUT_C;
        if(y<0 || x<0 || y>=span || x>=span) return -1;
        return (y*span+x)*channels+ct*64+k%64;
    endfunction

    function automatic logic signed [7:0] activation_at(input int idx);
        if(idx<0) return 8'sd0;
        if(mode!=2) return block_input(idx);
        if(!seen[OUTPUTS+idx]) $fatal(1,"P7-G conv2 reads missing conv1 result at %0d",idx);
        return mid_actual[idx];
    endfunction

    function automatic logic signed [7:0] weight_at(input int ct,k,n);
        int channels,idx;
        channels=mode==2 ? OUTPUT_C : INPUT_C;
        idx=((k/64)*channels+ct*64+k%64)*OUTPUT_C+channel_base+n;
        case(mode)
            0: return weight0[idx];
            1: return weight1[idx];
            default: return weight2[idx];
        endcase
    endfunction

    function automatic logic signed [31:0] shortcut_at(input int m,n);
        int idx;
        if(mode!=2 || !valid_m(m)) return 32'sd0;
        idx=output_index(m,n);
        if(!seen[idx]) $fatal(1,"P7-G conv2 missing signed shortcut at %0d",idx);
        return shortcut_actual[idx];
    endfunction

    function automatic logic signed [31:0] expected_acc(input int m,n,ct);
        int prefix_base,idx;
        if(!valid_m(m)) return 32'sd0;
        idx=output_index(m,n);
        if(ct==chunks-1) return accum[mode*OUTPUTS+idx];
        // Projection and conv1 contribute three saved prefixes each.
        prefix_base=3*mode;
        return prefix[(prefix_base+ct)*OUTPUTS+idx];
    endfunction

    function automatic logic signed [31:0] expected_post(input int m,n);
        if(!valid_m(m)) return tail_post[mode*OUTPUT_C+channel_base+n];
        return golden[mode*OUTPUTS+output_index(m,n)];
    endfunction

    always @(posedge clk) if(rst_n) begin : monitor
        int m,ct,k,idx;
        if($isunknown({busy,done,any_overflow}) || any_overflow!==1'b0)
            $fatal(1,"P7-G invalid status job=%0d",job);
        if(start) begin
            if(!running || busy || done) $fatal(1,"P7-G illegal start job=%0d",job);
            starts_seen++;
        end
        if(done) begin
            if(done_q || !running || segments!=POSITIONS*chunks || raw_writes!=POSITIONS || post_writes!=POSITIONS)
                $fatal(1,"P7-G early or duplicate done job=%0d",job);
            dones_seen++;
        end
        done_q=done;
        m=segments/chunks; ct=segments%chunks;

        if(fmap_wr_en) begin
            if(!load_req || m>=POSITIONS || act_loads>=k_len || fmap_wr_addr!==16'(act_loads))
                $fatal(1,"P7-G activation preload order job=%0d",job);
            act_loads++;
        end
        if(weight_wr_en) begin
            if(!load_req || m>=POSITIONS || wgt_loads>=k_len || weight_wr_addr!==16'(wgt_loads))
                $fatal(1,"P7-G weight preload order job=%0d",job);
            wgt_loads++;
        end
        if(load_done) begin
            if(!load_req || acks!=segments || act_loads!=k_len || wgt_loads!=k_len ||
               load_m_addr!==4'(m) || load_c_tile!==3'(ct))
                $fatal(1,"P7-G load acknowledgement job=%0d M=%0d C=%0d",job,m,ct);
            act_loads=0; wgt_loads=0; acks++;
        end
        if(dut.clear_pipe) begin
            if(dut.clear_acc!==(ct==0)) $fatal(1,"P7-G bad C-chunk clear policy job=%0d",job);
            clears++;
        end
        if(dut.pair_req_en) begin
            if(!running || m>=POSITIONS || dut.m_idx!==4'(m) || dut.c_idx!==3'(ct) || reqs>=k_len/2 ||
               dut.fetch_k_base!==16'(2*reqs) || dut.u_activation.rd_addr!==16'(reqs) ||
               dut.u_weight.bank_rd_addr[0]!==16'(reqs) || dut.u_weight.bank_rd_addr[1]!==16'(reqs))
                $fatal(1,"P7-G K request order job=%0d M=%0d C=%0d",job,m,ct);
            reqs++;
        end
        if(dut.feed_valid) begin
            k=2*feeds;
            if(feeds>=k_len/2 || dut.k_base!==16'(k) ||
               dut.act_rsp_valid!==2'b11 || dut.wgt_rsp_valid!==2'b11)
                $fatal(1,"P7-G invalid FEED job=%0d M=%0d C=%0d",job,m,ct);
            for(int p=0;p<2;p++) begin
                idx=source_index(m,ct,k+p);
                if(dut.act_pair_packed[p*8+:8]!==activation_at(idx))
                    $fatal(1,"P7-G activation mismatch job=%0d M=%0d C=%0d K=%0d",job,m,ct,k+p);
                if(!valid_m(m)) total_tail_inputs++;
                else if(idx<0) total_pad++;
                for(int n=0;n<LANES;n++)
                    if(dut.wgt_pair_packed[(p*LANES+n)*8+:8]!==weight_at(ct,k+p,n))
                        $fatal(1,"P7-G weight mismatch job=%0d M=%0d C=%0d K=%0d lane=%0d",job,m,ct,k+p,n);
            end
            feeds++; total_feeds++;
        end
        if(dut.k_done) begin
            if(reqs!=k_len/2 || feeds!=k_len/2 || dut.raw_valid)
                $fatal(1,"P7-G incorrect segment completion job=%0d M=%0d C=%0d",job,m,ct);
            for(int n=0;n<LANES;n++)
                if(dut.k_result_packed[n*32+:32]!==expected_acc(m,n,ct))
                    $fatal(1,"P7-G segment result mismatch job=%0d M=%0d C=%0d lane=%0d",job,m,ct,n);
            segments++; reqs=0; feeds=0;
        end
        if(dut.raw_valid) begin
            if(raw_writes>=POSITIONS || dut.m_idx!==4'(raw_writes) || segments!=chunks*(raw_writes+1))
                $fatal(1,"P7-G unexpected raw write job=%0d",job);
            for(int n=0;n<LANES;n++)
                if(dut.k_result_packed[n*32+:32]!==expected_acc(raw_writes,n,chunks-1) ||
                   dut.skip_mem[raw_writes][n*32+:32]!==shortcut_at(raw_writes,n))
                    $fatal(1,"P7-G INT32/shortcut mismatch job=%0d M=%0d lane=%0d",job,raw_writes,n);
            raw_writes++;
        end
        if(dut.post_valid[0]) begin
            if(dut.post_valid!==8'hff || post_writes>=POSITIONS || dut.m_idx!==4'(post_writes))
                $fatal(1,"P7-G invalid postprocess write job=%0d",job);
            for(int n=0;n<LANES;n++)
                if(dut.post_data[n*32+:32]!==expected_post(post_writes,n))
                    $fatal(1,"P7-G postprocessing mismatch job=%0d M=%0d lane=%0d",job,post_writes,n);
            post_writes++;
        end
    end

    task automatic load_segment(input int m,ct);
        int waited;
        waited=0;
        while(load_req!==1'b1 && waited<2000) begin @(posedge clk); #2; waited++; end
        if(load_req!==1'b1 || load_m_addr!==4'(m) || load_c_tile!==3'(ct))
            $fatal(1,"P7-G load request missing job=%0d M=%0d C=%0d",job,m,ct);
        for(int k=0;k<k_len;k++) begin
            @(negedge clk); fmap_wr_en=1; fmap_wr_addr=16'(k);
            fmap_wr_data=activation_at(source_index(m,ct,k));
        end
        @(negedge clk); fmap_wr_en=0;
        for(int k=0;k<k_len;k++) begin
            @(negedge clk); weight_wr_en=1; weight_wr_addr=16'(k);
            for(int n=0;n<LANES;n++) weight_wr_data[n*8+:8]=weight_at(ct,k,n);
        end
        @(negedge clk); weight_wr_en=0; load_done=1;
        @(negedge clk); load_done=0;
        if(load_req!==1'b0) $fatal(1,"P7-G load acknowledgement not consumed job=%0d",job);
    endtask

    task automatic read_tile;
        int idx,phase_idx;
        for(int m=0;m<POSITIONS;m++)
            for(int n=0;n<LANES;n++) begin
                @(negedge clk); out_rd_en=1; out_rd_addr=16'(m); out_rd_lane_sel=3'(n);
                @(posedge clk); #2;
                if(out_rd_valid!==1'b1 || out_rd_lane_valid!==1'b1 || out_rd_data!==expected_post(m,n))
                    $fatal(1,"P7-G readback mismatch mode=%0d job=%0d M=%0d lane=%0d got=%0d want=%0d",
                           mode,job,m,n,out_rd_data,expected_post(m,n));
                if(valid_m(m)) begin
                    idx=output_index(m,n); phase_idx=mode*OUTPUTS+idx;
                    if(seen[phase_idx]) $fatal(1,"P7-G duplicate readback mode=%0d index=%0d",mode,idx);
                    if(mode==0) begin
                        shortcut_actual[idx]=out_rd_data;
                        if(out_rd_data<0) negative_shortcuts++;
                    end
                    if(mode==1) mid_actual[idx]=out_rd_data[7:0];
                    if(CHAIN_MODE && mode==2) final_actual[idx]=out_rd_data[7:0];
                    seen[phase_idx]=1;
                    total_valid++; phase_valid[mode]++;
                end else total_tail_reads++;
                reads++;
            end
        @(negedge clk); out_rd_en=0;
        @(posedge clk); #2;
        if(out_rd_valid!==1'b0) $fatal(1,"P7-G stale readback valid");
    endtask

    task automatic run_tile;
        int waited,idx;
        @(negedge clk);
        if(busy || done || load_req) $fatal(1,"P7-G tile started before idle");
        segments=0; reqs=0; feeds=0; act_loads=0; wgt_loads=0; acks=0; clears=0;
        raw_writes=0; post_writes=0; reads=0;
        cfg_mode=2'(mode);
        for(int n=0;n<LANES;n++) begin
            idx=mode*OUTPUT_C+channel_base+n;
            channel_bias[n*32+:32]=biases[idx]; channel_multiplier[n*32+:32]=multipliers[idx];
        end
        for(int m=0;m<POSITIONS;m++) begin
            @(negedge clk); skip_wr_en=1; skip_wr_addr=4'(m);
            for(int n=0;n<LANES;n++) skip_wr_data[n*32+:32]=shortcut_at(m,n);
        end
        @(negedge clk); skip_wr_en=0;
        @(negedge clk); running=1; start=1;
        @(negedge clk); start=0; cfg_mode=3; channel_bias='x; channel_multiplier='x;
        for(int m=0;m<POSITIONS;m++)
            for(int ct=0;ct<chunks;ct++) load_segment(m,ct);
        waited=0;
        while(done!==1'b1 && waited<2000) begin @(posedge clk); #2; waited++; end
        if(done!==1'b1) $fatal(1,"P7-G tile timeout job=%0d",job);
        read_tile();
        if(segments!=POSITIONS*chunks || acks!=segments || clears!=segments || raw_writes!=POSITIONS ||
           post_writes!=POSITIONS || reads!=POSITIONS*LANES || dones_seen!=job+1)
            $fatal(1,"P7-G tile coverage job=%0d",job);
        total_segments+=segments;
        total_post_writes+=post_writes;
        @(negedge clk); running=0; job++;
    endtask

    task automatic load_vectors;
        if (CHAIN_MODE) begin
            if (!$value$plusargs("P7N_LAYER40_DATA_DIR=%s",data_dir)) begin
                data_dir="../../../../../reference/p7n_layer4_head/layer4_0";
                if (!exists({data_dir,"/input.mem"})) data_dir="reference/p7n_layer4_head/layer4_0";
            end
        end else if(!$value$plusargs("P7G_LAYER40_DATA_DIR=%s",data_dir)) begin
            data_dir="../../../../../reference/p7g_layer4_0";
            if(!exists({data_dir,"/input.mem"})) data_dir="reference/p7g_layer4_0";
        end
        if(!exists({data_dir,"/input.mem"})) $fatal(1,"P7-G missing vectors in %s",data_dir);
        $readmemh({data_dir,"/input.mem"},input_q);
        $readmemh({data_dir,"/weight0.mem"},weight0);
        $readmemh({data_dir,"/weight1.mem"},weight1);
        $readmemh({data_dir,"/weight2.mem"},weight2);
        $readmemh({data_dir,"/biases.mem"},biases);
        $readmemh({data_dir,"/multipliers.mem"},multipliers);
        $readmemh({data_dir,"/prefix.mem"},prefix);
        $readmemh({data_dir,"/acc.mem"},accum);
        $readmemh({data_dir,"/output.mem"},golden);
        $readmemh({data_dir,"/tail.mem"},tail_post);
        for(int i=0;i<INPUTS;i++)
            if($isunknown(input_q[i]) || input_q[i]<0) $fatal(1,"P7-G invalid input at %0d",i);
        for(int i=0;i<W0;i++) if($isunknown(weight0[i])) $fatal(1,"P7-G missing weight0 at %0d",i);
        for(int i=0;i<W1;i++) if($isunknown(weight1[i])) $fatal(1,"P7-G missing weight1 at %0d",i);
        for(int i=0;i<W2;i++) if($isunknown(weight2[i])) $fatal(1,"P7-G missing weight2 at %0d",i);
        for(int i=0;i<3*OUTPUT_C;i++)
            if($isunknown({biases[i],multipliers[i],tail_post[i]}) || multipliers[i]<=0)
                $fatal(1,"P7-G invalid bias/multiplier/tail at %0d",i);
        for(int i=0;i<13*OUTPUTS;i++) if($isunknown(prefix[i])) $fatal(1,"P7-G missing prefix at %0d",i);
        for(int i=0;i<3*OUTPUTS;i++)
            if($isunknown({accum[i],golden[i]}) || (i>=OUTPUTS && (golden[i]<0 || golden[i]>127)))
                $fatal(1,"P7-G invalid reference outputs at %0d",i);
        vectors_ready=1;
    endtask

    initial begin : stimulus
        int phase_jobs,want_jobs,want_lanes,spatial,ng;
        bit seen_expected;
        rst_n=0; start=0; cfg_mode=0; channel_bias=0; channel_multiplier=0;
        fmap_wr_en=0; weight_wr_en=0; skip_wr_en=0; out_rd_en=0; load_done=0;
        fmap_wr_addr=0; weight_wr_addr=0; skip_wr_addr=0; out_rd_addr=0;
        fmap_wr_data=0; weight_wr_data=0; skip_wr_data=0; out_rd_lane_sel=0;
        mode=0; k_len=64; chunks=4; origin_y=0; origin_x=0; channel_base=0; job=0; running=0; done_q=0;
        segments=0; reqs=0; feeds=0; act_loads=0; wgt_loads=0; acks=0; clears=0;
        raw_writes=0; post_writes=0; reads=0;
        starts_seen=0; dones_seen=0; total_feeds=0; total_pad=0; total_tail_inputs=0;
        total_valid=0; total_tail_reads=0; negative_shortcuts=0; total_segments=0; total_post_writes=0;
        for(int i=0;i<3;i++) phase_valid[i]=0;
        chain_samples=0; chain_done=0; vectors_ready=0;
        if (CHAIN_MODE && SMOKE_ONLY) $fatal(1,"P7-N requires the full residual block");
        load_vectors();
        if (CHAIN_MODE) begin
            $display("INFO: P7-G layer4.0 waiting for %0d upstream samples",INPUTS);
            wait (chain_samples==INPUTS);
        end else $display("INFO: P7-G layer4.0 uses the verified P7-F boundary, smoke=%0b",SMOKE_ONLY);
        repeat(4) @(negedge clk); rst_n=1;
        for(mode=0;mode<3;mode++) begin
            k_len=mode==0?64:576; chunks=mode==2?8:4;
            phase_jobs=0;
            want_jobs=SMOKE_ONLY && mode!=1 ? 2 : TILE_ROWS*TILE_ROWS*GROUPS;
            want_lanes=mode==1 ? OUTPUTS : FINAL_OUTPUTS;
            for(int ty=0;ty<TILE_ROWS;ty++)
                for(int tx=0;tx<TILE_ROWS;tx++)
                    for(int nt=0;nt<GROUPS;nt++) begin
                        if(!selected(mode,ty,tx,nt)) continue;
                        origin_y=ty*TILE; origin_x=tx*TILE; channel_base=nt*LANES;
                        run_tile(); phase_jobs++;
                        if(phase_jobs%32==0 || phase_jobs==1 || phase_jobs==want_jobs)
                            $display("INFO: P7-G mode=%0d checked %0d/%0d Tiles at (%0d,%0d), oc=%0d",
                                     mode,phase_jobs,want_jobs,origin_y,origin_x,channel_base);
                    end
            for(int i=0;i<OUTPUTS;i++) begin
                spatial=i/OUTPUT_C; ng=(i%OUTPUT_C)/LANES;
                seen_expected=selected(mode,spatial/SIDE/TILE,(spatial%SIDE)/TILE,ng);
                if(seen[mode*OUTPUTS+i]!=seen_expected)
                    $fatal(1,"P7-G valid output coverage mode=%0d index=%0d",mode,i);
            end
            if(phase_jobs!=want_jobs || phase_valid[mode]!=want_lanes)
                $fatal(1,"P7-G phase totals mode=%0d",mode);
            $display("PHASE PASS: P7-G mode=%0d, %0d Tiles, %0d valid readbacks",mode,phase_jobs,phase_valid[mode]);
        end
        if(starts_seen!=ALL_JOBS || dones_seen!=ALL_JOBS || job!=ALL_JOBS || total_feeds!=ALL_FEEDS ||
           total_segments!=ALL_SEGMENTS || total_post_writes!=ALL_JOBS*POSITIONS ||
           total_valid!=VALID_READS || total_tail_reads!=TAIL_READS || total_pad!=PAD_INPUTS ||
           total_tail_inputs!=TAIL_INPUTS || negative_shortcuts==0)
            $fatal(1,"P7-G totals mismatch: jobs=%0d segments=%0d writes=%0d feeds=%0d valid=%0d tail=%0d pad=%0d tail_in=%0d neg=%0d",
                   job,total_segments,total_post_writes,total_feeds,total_valid,total_tail_reads,total_pad,total_tail_inputs,negative_shortcuts);
        $display("INFO: P7-G %0d start/dones, %0d C loads/acks, %0d pair FEED, %0d post writes",
                 job,total_segments,total_feeds,total_post_writes);
        $display("INFO: P7-G %0d signed negative shortcuts, %0d checked and excluded tail readbacks",
                 negative_shortcuts,total_tail_reads);
        if (CHAIN_MODE) begin
            $display("INFO: P7-G layer4.0 ready, %0d valid outputs",phase_valid[2]);
            chain_done=1;
        end else if(SMOKE_ONLY)
            $display("PASS: P7-G layer4.0 smoke, %0d Tiles, %0d/%0d final INT8 outputs correct",
                     job,phase_valid[2],FINAL_OUTPUTS);
        else
            $display("PASS: P7-G layer4.0 full block, %0d Tiles, %0d/%0d final INT8 outputs correct",
                     job,phase_valid[2],FINAL_OUTPUTS);
        if (!CHAIN_MODE) $finish;
    end
    initial begin
        if (CHAIN_MODE) wait (chain_samples==INPUTS);
        #2_000_000_000;
        if (!chain_done) $fatal(1,"P7-G global simulation timeout");
    end
endmodule
