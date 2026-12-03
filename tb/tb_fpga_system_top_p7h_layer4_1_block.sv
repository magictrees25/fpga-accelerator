`timescale 1ns / 1ps

// Both convolutions use mode 2 of the P7-G DUT. Conv1 uses a zero shortcut;
// conv2 consumes actual conv1 readbacks and adds the original block input.
module tb_fpga_system_top_p7h_layer4_1_block #(
    parameter bit SMOKE_ONLY=0,
    parameter bit CHAIN_MODE=0
);
    localparam int SIDE=7, OUTPUT_C=512, K_LEN=576, C_CHUNKS=8;
    localparam int TILE=4, POSITIONS=TILE*TILE, LANES=8, GROUPS=OUTPUT_C/LANES;
    localparam int TILE_ROWS=(SIDE+TILE-1)/TILE;
    localparam int OUTPUTS=SIDE*SIDE*OUTPUT_C, WEIGHTS=9*OUTPUT_C*OUTPUT_C;
    localparam int CONV1_TILES=TILE_ROWS*TILE_ROWS*GROUPS;
    localparam int FINAL_TILES=SMOKE_ONLY ? 2 : CONV1_TILES;
    localparam int FINAL_OUTPUTS=SMOKE_ONLY ? 200 : OUTPUTS;
    localparam int ALL_JOBS=CONV1_TILES+FINAL_TILES;
    localparam int ALL_SEGMENTS=ALL_JOBS*POSITIONS*C_CHUNKS;
    localparam int ALL_FEEDS=ALL_SEGMENTS*(K_LEN/2);
    localparam int VALID_READS=OUTPUTS+FINAL_OUTPUTS;
    localparam int TAIL_READS=ALL_JOBS*POSITIONS*LANES-VALID_READS;
    localparam int PAD_INPUTS=SMOKE_ONLY ? 2641920 : 5242880;
    localparam int TAIL_INPUTS=SMOKE_ONLY ? 4455936 : 8847360;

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
    fpga_system_top_p7g_layer4_0_tile dut (.*);

    logic signed [7:0] input_q[0:OUTPUTS-1], mid_actual[0:OUTPUTS-1];
    logic signed [7:0] weights[0:2*WEIGHTS-1];
    logic signed [7:0] chain_input[0:(CHAIN_MODE ? OUTPUTS : 1)-1];
    logic signed [7:0] final_actual[0:(CHAIN_MODE ? OUTPUTS : 1)-1];
    logic signed [31:0] biases[0:2*OUTPUT_C-1], multipliers[0:2*OUTPUT_C-1], tail_post[0:2*OUTPUT_C-1];
    logic signed [31:0] prefix[0:2*(C_CHUNKS-1)*OUTPUTS-1], accum[0:2*OUTPUTS-1], golden[0:2*OUTPUTS-1];
    bit seen[0:2*OUTPUTS-1];

    int layer,origin_y,origin_x,channel_base,job;
    int segments,reqs,feeds,act_loads,wgt_loads,acks,clears,raw_writes,post_writes,reads;
    int starts_seen,dones_seen,total_feeds,total_pad,total_tail_inputs,total_valid,total_tail_reads;
    int phase_valid[0:1],nonzero_shortcuts,total_segments,total_post_writes;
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
        if (!CHAIN_MODE || !vectors_ready || index<0 || index>=OUTPUTS || index!=chain_samples)
            $fatal(1,"P7-H unexpected handoff index=%0d received=%0d",index,chain_samples);
        if ($isunknown(sample) || sample!==input_q[index])
            $fatal(1,"P7-H actual input differs from reference at HWC index %0d",index);
        chain_input[index]=sample;
        chain_samples++;
    endtask

    function automatic logic signed [7:0] block_input(input int index);
        return CHAIN_MODE ? chain_input[index] : input_q[index];
    endfunction

    function automatic logic signed [7:0] get_chain_sample(input int index);
        if (!CHAIN_MODE || !chain_done || index<0 || index>=OUTPUTS)
            $fatal(1,"P7-H layer4.1 DUT readback unavailable at index %0d",index);
        if (!seen[1*OUTPUTS+index])
            $fatal(1,"P7-H missing layer4.1 DUT readback at index %0d",index);
        return final_actual[index];
    endfunction

    function automatic bit selected(input int which,ty,tx,ng);
        if(!SMOKE_ONLY) return 1;
        // The chosen conv2 windows need activations from all four conv1 spatial tiles.
        if(which==0) return 1;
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
        int y,x;
        if(!valid_m(m)) return -1;
        y=origin_y+m/TILE+k/192-1;
        x=origin_x+m%TILE+(k/64)%3-1;
        if(y<0 || x<0 || y>=SIDE || x>=SIDE) return -1;
        return (y*SIDE+x)*OUTPUT_C+ct*64+k%64;
    endfunction

    function automatic logic signed [7:0] activation_at(input int idx);
        if(idx<0) return 8'sd0;
        if(layer==0) return block_input(idx);
        if(!seen[idx]) $fatal(1,"P7-H conv2 reads missing conv1 result at %0d",idx);
        return mid_actual[idx];
    endfunction

    function automatic logic signed [7:0] weight_at(input int ct,k,n);
        int ci;
        ci=(k/64)*OUTPUT_C+ct*64+k%64;
        return weights[layer*WEIGHTS+ci*OUTPUT_C+channel_base+n];
    endfunction

    function automatic logic signed [31:0] shortcut_at(input int m,n);
        if(layer==0 || !valid_m(m)) return 32'sd0;
        return int'($signed(block_input(output_index(m,n))));
    endfunction

    function automatic logic signed [31:0] expected_acc(input int m,n,ct);
        int idx;
        if(!valid_m(m)) return 32'sd0;
        idx=output_index(m,n);
        if(ct==C_CHUNKS-1) return accum[layer*OUTPUTS+idx];
        return prefix[((C_CHUNKS-1)*layer+ct)*OUTPUTS+idx];
    endfunction

    function automatic logic signed [31:0] expected_post(input int m,n);
        if(!valid_m(m)) return tail_post[layer*OUTPUT_C+channel_base+n];
        return golden[layer*OUTPUTS+output_index(m,n)];
    endfunction

    always @(posedge clk) if(rst_n) begin : monitor
        int m,ct,k,idx;
        if($isunknown({busy,done,any_overflow}) || any_overflow!==1'b0)
            $fatal(1,"P7-H invalid status job=%0d",job);
        if(start) begin
            if(!running || busy || done) $fatal(1,"P7-H illegal start job=%0d",job);
            starts_seen++;
        end
        if(done) begin
            if(done_q || !running || segments!=POSITIONS*C_CHUNKS || raw_writes!=POSITIONS || post_writes!=POSITIONS)
                $fatal(1,"P7-H early or duplicate done job=%0d",job);
            dones_seen++;
        end
        done_q=done;
        m=segments/C_CHUNKS; ct=segments%C_CHUNKS;

        if(fmap_wr_en) begin
            if(!load_req || m>=POSITIONS || act_loads>=K_LEN || fmap_wr_addr!==16'(act_loads))
                $fatal(1,"P7-H activation preload order job=%0d",job);
            act_loads++;
        end
        if(weight_wr_en) begin
            if(!load_req || m>=POSITIONS || wgt_loads>=K_LEN || weight_wr_addr!==16'(wgt_loads))
                $fatal(1,"P7-H weight preload order job=%0d",job);
            wgt_loads++;
        end
        if(load_done) begin
            if(!load_req || acks!=segments || act_loads!=K_LEN || wgt_loads!=K_LEN ||
               load_m_addr!==4'(m) || load_c_tile!==3'(ct))
                $fatal(1,"P7-H load acknowledgement job=%0d M=%0d C=%0d",job,m,ct);
            act_loads=0; wgt_loads=0; acks++;
        end
        if(dut.clear_pipe) begin
            if(dut.clear_acc!==(ct==0)) $fatal(1,"P7-H bad C-chunk clear policy job=%0d",job);
            clears++;
        end
        if(dut.pair_req_en) begin
            if(!running || m>=POSITIONS || dut.m_idx!==4'(m) || dut.c_idx!==3'(ct) || reqs>=K_LEN/2 ||
               dut.fetch_k_base!==16'(2*reqs) || dut.u_activation.rd_addr!==16'(reqs) ||
               dut.u_weight.bank_rd_addr[0]!==16'(reqs) || dut.u_weight.bank_rd_addr[1]!==16'(reqs))
                $fatal(1,"P7-H K request order job=%0d M=%0d C=%0d",job,m,ct);
            reqs++;
        end
        if(dut.feed_valid) begin
            k=2*feeds;
            if(feeds>=K_LEN/2 || dut.k_base!==16'(k) ||
               dut.act_rsp_valid!==2'b11 || dut.wgt_rsp_valid!==2'b11)
                $fatal(1,"P7-H invalid FEED job=%0d M=%0d C=%0d",job,m,ct);
            for(int p=0;p<2;p++) begin
                idx=source_index(m,ct,k+p);
                if(dut.act_pair_packed[p*8+:8]!==activation_at(idx))
                    $fatal(1,"P7-H activation mismatch job=%0d M=%0d C=%0d K=%0d",job,m,ct,k+p);
                if(!valid_m(m)) total_tail_inputs++;
                else if(idx<0) total_pad++;
                for(int n=0;n<LANES;n++)
                    if(dut.wgt_pair_packed[(p*LANES+n)*8+:8]!==weight_at(ct,k+p,n))
                        $fatal(1,"P7-H weight mismatch job=%0d M=%0d C=%0d K=%0d lane=%0d",job,m,ct,k+p,n);
            end
            feeds++; total_feeds++;
        end
        if(dut.k_done) begin
            if(reqs!=K_LEN/2 || feeds!=K_LEN/2 || dut.raw_valid)
                $fatal(1,"P7-H incorrect segment completion job=%0d M=%0d C=%0d",job,m,ct);
            for(int n=0;n<LANES;n++)
                if(dut.k_result_packed[n*32+:32]!==expected_acc(m,n,ct))
                    $fatal(1,"P7-H segment result mismatch job=%0d M=%0d C=%0d lane=%0d",job,m,ct,n);
            segments++; reqs=0; feeds=0;
        end
        if(dut.raw_valid) begin
            if(raw_writes>=POSITIONS || dut.m_idx!==4'(raw_writes) || segments!=C_CHUNKS*(raw_writes+1))
                $fatal(1,"P7-H unexpected raw write job=%0d",job);
            for(int n=0;n<LANES;n++)
                if(dut.k_result_packed[n*32+:32]!==expected_acc(raw_writes,n,C_CHUNKS-1) ||
                   dut.skip_mem[raw_writes][n*32+:32]!==shortcut_at(raw_writes,n))
                    $fatal(1,"P7-H INT32/shortcut mismatch job=%0d M=%0d lane=%0d",job,raw_writes,n);
            raw_writes++;
        end
        if(dut.post_valid[0]) begin
            if(dut.post_valid!==8'hff || post_writes>=POSITIONS || dut.m_idx!==4'(post_writes))
                $fatal(1,"P7-H invalid postprocess write job=%0d",job);
            for(int n=0;n<LANES;n++)
                if(dut.post_data[n*32+:32]!==expected_post(post_writes,n))
                    $fatal(1,"P7-H postprocessing mismatch job=%0d M=%0d lane=%0d",job,post_writes,n);
            post_writes++;
        end
    end

    task automatic load_segment(input int m,ct);
        int waited;
        waited=0;
        while(load_req!==1'b1 && waited<2000) begin @(posedge clk); #2; waited++; end
        if(load_req!==1'b1 || load_m_addr!==4'(m) || load_c_tile!==3'(ct))
            $fatal(1,"P7-H load request missing job=%0d M=%0d C=%0d",job,m,ct);
        for(int k=0;k<K_LEN;k++) begin
            @(negedge clk); fmap_wr_en=1; fmap_wr_addr=16'(k);
            fmap_wr_data=activation_at(source_index(m,ct,k));
        end
        @(negedge clk); fmap_wr_en=0;
        for(int k=0;k<K_LEN;k++) begin
            @(negedge clk); weight_wr_en=1; weight_wr_addr=16'(k);
            for(int n=0;n<LANES;n++) weight_wr_data[n*8+:8]=weight_at(ct,k,n);
        end
        @(negedge clk); weight_wr_en=0; load_done=1;
        @(negedge clk); load_done=0;
        if(load_req!==1'b0) $fatal(1,"P7-H load acknowledgement not consumed job=%0d",job);
    endtask

    task automatic read_tile;
        int idx,phase_idx;
        for(int m=0;m<POSITIONS;m++)
            for(int n=0;n<LANES;n++) begin
                @(negedge clk); out_rd_en=1; out_rd_addr=16'(m); out_rd_lane_sel=3'(n);
                @(posedge clk); #2;
                if(out_rd_valid!==1'b1 || out_rd_lane_valid!==1'b1 || out_rd_data!==expected_post(m,n))
                    $fatal(1,"P7-H readback mismatch layer=%0d job=%0d M=%0d lane=%0d got=%0d want=%0d",
                           layer,job,m,n,out_rd_data,expected_post(m,n));
                if(valid_m(m)) begin
                    idx=output_index(m,n); phase_idx=layer*OUTPUTS+idx;
                    if(seen[phase_idx]) $fatal(1,"P7-H duplicate readback layer=%0d index=%0d",layer,idx);
                    if(layer==0) mid_actual[idx]=out_rd_data[7:0];
                    else begin
                        if(block_input(idx)!=0) nonzero_shortcuts++;
                        if(CHAIN_MODE) final_actual[idx]=out_rd_data[7:0];
                    end
                    seen[phase_idx]=1;
                    total_valid++; phase_valid[layer]++;
                end else total_tail_reads++;
                reads++;
            end
        @(negedge clk); out_rd_en=0;
        @(posedge clk); #2;
        if(out_rd_valid!==1'b0) $fatal(1,"P7-H stale readback valid");
    endtask

    task automatic run_tile;
        int waited,idx;
        @(negedge clk);
        if(busy || done || load_req) $fatal(1,"P7-H tile started before idle");
        segments=0; reqs=0; feeds=0; act_loads=0; wgt_loads=0; acks=0; clears=0;
        raw_writes=0; post_writes=0; reads=0;
        cfg_mode=2'd2;
        for(int n=0;n<LANES;n++) begin
            idx=layer*OUTPUT_C+channel_base+n;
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
            for(int ct=0;ct<C_CHUNKS;ct++) load_segment(m,ct);
        waited=0;
        while(done!==1'b1 && waited<2000) begin @(posedge clk); #2; waited++; end
        if(done!==1'b1) $fatal(1,"P7-H tile timeout job=%0d",job);
        read_tile();
        if(segments!=POSITIONS*C_CHUNKS || acks!=segments || clears!=segments || raw_writes!=POSITIONS ||
           post_writes!=POSITIONS || reads!=POSITIONS*LANES || dones_seen!=job+1)
            $fatal(1,"P7-H tile coverage job=%0d",job);
        total_segments+=segments;
        total_post_writes+=post_writes;
        @(negedge clk); running=0; job++;
    endtask

    task automatic load_vectors;
        if (CHAIN_MODE) begin
            if (!$value$plusargs("P7N_LAYER41_DATA_DIR=%s",data_dir)) begin
                data_dir="../../../../../reference/p7n_layer4_head/layer4_1";
                if (!exists({data_dir,"/input.mem"})) data_dir="reference/p7n_layer4_head/layer4_1";
            end
        end else if(!$value$plusargs("P7H_LAYER41_DATA_DIR=%s",data_dir)) begin
            data_dir="../../../../../reference/p7h_layer4_1";
            if(!exists({data_dir,"/input.mem"})) data_dir="reference/p7h_layer4_1";
        end
        if(!exists({data_dir,"/input.mem"})) $fatal(1,"P7-H missing vectors in %s",data_dir);
        $readmemh({data_dir,"/input.mem"},input_q);
        $readmemh({data_dir,"/weights.mem"},weights);
        $readmemh({data_dir,"/biases.mem"},biases);
        $readmemh({data_dir,"/multipliers.mem"},multipliers);
        $readmemh({data_dir,"/prefix.mem"},prefix);
        $readmemh({data_dir,"/acc.mem"},accum);
        $readmemh({data_dir,"/output.mem"},golden);
        $readmemh({data_dir,"/tail.mem"},tail_post);
        for(int i=0;i<OUTPUTS;i++)
            if($isunknown(input_q[i]) || input_q[i]<0) $fatal(1,"P7-H invalid input at %0d",i);
        for(int i=0;i<2*WEIGHTS;i++) if($isunknown(weights[i])) $fatal(1,"P7-H missing weight at %0d",i);
        for(int i=0;i<2*OUTPUT_C;i++)
            if($isunknown({biases[i],multipliers[i],tail_post[i]}) || multipliers[i]<=0)
                $fatal(1,"P7-H invalid bias/multiplier/tail at %0d",i);
        for(int i=0;i<2*(C_CHUNKS-1)*OUTPUTS;i++) if($isunknown(prefix[i])) $fatal(1,"P7-H missing prefix at %0d",i);
        for(int i=0;i<2*OUTPUTS;i++)
            if($isunknown({accum[i],golden[i]}) || golden[i]<0 || golden[i]>127)
                $fatal(1,"P7-H invalid reference outputs at %0d",i);
        vectors_ready=1;
    endtask

    initial begin : stimulus
        int phase_jobs,want_jobs,want_lanes,spatial,ng;
        bit seen_expected;
        rst_n=0; start=0; cfg_mode=0; channel_bias=0; channel_multiplier=0;
        fmap_wr_en=0; weight_wr_en=0; skip_wr_en=0; out_rd_en=0; load_done=0;
        fmap_wr_addr=0; weight_wr_addr=0; skip_wr_addr=0; out_rd_addr=0;
        fmap_wr_data=0; weight_wr_data=0; skip_wr_data=0; out_rd_lane_sel=0;
        layer=0; origin_y=0; origin_x=0; channel_base=0; job=0; running=0; done_q=0;
        segments=0; reqs=0; feeds=0; act_loads=0; wgt_loads=0; acks=0; clears=0;
        raw_writes=0; post_writes=0; reads=0;
        starts_seen=0; dones_seen=0; total_feeds=0; total_pad=0; total_tail_inputs=0;
        total_valid=0; total_tail_reads=0; nonzero_shortcuts=0; total_segments=0; total_post_writes=0;
        for(int i=0;i<2;i++) phase_valid[i]=0;
        chain_samples=0; chain_done=0; vectors_ready=0;
        if (CHAIN_MODE && SMOKE_ONLY) $fatal(1,"P7-N requires the full residual block");
        load_vectors();
        if (CHAIN_MODE) begin
            $display("INFO: P7-H layer4.1 waiting for %0d upstream samples",OUTPUTS);
            wait (chain_samples==OUTPUTS);
        end else $display("INFO: P7-H layer4.1 uses the verified P7-G boundary, smoke=%0b",SMOKE_ONLY);
        repeat(4) @(negedge clk); rst_n=1;
        for(layer=0;layer<2;layer++) begin
            phase_jobs=0;
            want_jobs=layer==0 ? CONV1_TILES : FINAL_TILES;
            want_lanes=layer==0 ? OUTPUTS : FINAL_OUTPUTS;
            for(int ty=0;ty<TILE_ROWS;ty++)
                for(int tx=0;tx<TILE_ROWS;tx++)
                    for(int nt=0;nt<GROUPS;nt++) begin
                        if(!selected(layer,ty,tx,nt)) continue;
                        origin_y=ty*TILE; origin_x=tx*TILE; channel_base=nt*LANES;
                        run_tile(); phase_jobs++;
                        if(phase_jobs%32==0 || phase_jobs==1 || phase_jobs==want_jobs)
                            $display("INFO: P7-H conv%0d checked %0d/%0d Tiles at (%0d,%0d), oc=%0d",
                                     layer+1,phase_jobs,want_jobs,origin_y,origin_x,channel_base);
                    end
            for(int i=0;i<OUTPUTS;i++) begin
                spatial=i/OUTPUT_C; ng=(i%OUTPUT_C)/LANES;
                seen_expected=selected(layer,spatial/SIDE/TILE,(spatial%SIDE)/TILE,ng);
                if(seen[layer*OUTPUTS+i]!=seen_expected)
                    $fatal(1,"P7-H valid output coverage layer=%0d index=%0d",layer,i);
            end
            if(phase_jobs!=want_jobs || phase_valid[layer]!=want_lanes)
                $fatal(1,"P7-H phase totals layer=%0d",layer);
            $display("PHASE PASS: P7-H conv%0d, %0d Tiles, %0d valid readbacks",layer+1,phase_jobs,phase_valid[layer]);
        end
        if(starts_seen!=ALL_JOBS || dones_seen!=ALL_JOBS || job!=ALL_JOBS || total_feeds!=ALL_FEEDS ||
           total_segments!=ALL_SEGMENTS || total_post_writes!=ALL_JOBS*POSITIONS ||
           total_valid!=VALID_READS || total_tail_reads!=TAIL_READS || total_pad!=PAD_INPUTS ||
           total_tail_inputs!=TAIL_INPUTS || nonzero_shortcuts==0)
            $fatal(1,"P7-H totals mismatch: jobs=%0d segments=%0d writes=%0d feeds=%0d valid=%0d tail=%0d pad=%0d tail_in=%0d skip=%0d",
                   job,total_segments,total_post_writes,total_feeds,total_valid,total_tail_reads,total_pad,total_tail_inputs,nonzero_shortcuts);
        $display("INFO: P7-H %0d start/dones, %0d C loads/acks, %0d pair FEED, %0d post writes",
                 job,total_segments,total_feeds,total_post_writes);
        $display("INFO: P7-H %0d nonzero identity inputs, %0d checked and excluded tail readbacks",
                 nonzero_shortcuts,total_tail_reads);
        if (CHAIN_MODE) begin
            $display("INFO: P7-H layer4.1 ready, %0d valid outputs",phase_valid[1]);
            chain_done=1;
        end else if(SMOKE_ONLY)
            $display("PASS: P7-H layer4.1 smoke, %0d Tiles, %0d/%0d final INT8 outputs correct",
                     job,phase_valid[1],FINAL_OUTPUTS);
        else
            $display("PASS: P7-H layer4.1 full block, %0d Tiles, %0d/%0d final INT8 outputs correct",
                     job,phase_valid[1],FINAL_OUTPUTS);
        if (!CHAIN_MODE) $finish;
    end
    initial begin
        if (CHAIN_MODE) wait (chain_samples==OUTPUTS);
        #2_000_000_000;
        if (!chain_done) $fatal(1,"P7-H global simulation timeout");
    end
endmodule
