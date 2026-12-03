`timescale 1ns / 1ps

module tb_fpga_system_top_p7i_classification_head #(parameter bit CHAIN_MODE=0);
    localparam int FRAMES=2, PIXELS=49, CHANNELS=512, CLASSES=1000, LANES=8;
    localparam int INPUTS=PIXELS*CHANNELS, GROUPS=CLASSES/LANES;
    localparam int RUN_FRAMES=CHAIN_MODE ? 1 : FRAMES;

    logic clk=0;
    always #5 clk=~clk;
    logic rst_n, start, busy, done, error;
    logic fmap_valid, fmap_ready, params_valid, params_ready, weight_valid, weight_ready;
    logic [7:0] fmap_data;
    logic [6:0] group_index;
    logic [255:0] group_bias, group_multiplier, logits_data;
    logic [63:0] weight_data;
    logic logits_valid, logits_ready;
    logic [9:0] logits_class_base;
    fpga_system_top_p7i_classification_head dut (.*);

    logic [7:0] fmap_ref[0:FRAMES*INPUTS-1], pooled_ref[0:FRAMES*CHANNELS-1];
    logic signed [7:0] chain_input[0:(CHAIN_MODE ? INPUTS : 1)-1];
    logic signed [31:0] chain_logits[0:(CHAIN_MODE ? CLASSES : 1)-1];
    logic [63:0] weights[0:GROUPS*CHANNELS-1];
    logic signed [31:0] biases[0:CLASSES-1], multipliers[0:CLASSES-1];
    logic signed [31:0] raw_ref[0:FRAMES*CLASSES-1], logits_ref[0:FRAMES*CLASSES-1];
    logic [15:0] top5_ref[0:FRAMES*5-1];
    int best_class[0:4];
    logic signed [31:0] best_score[0:4];
    int frame, fmap_count, pool_count, group_count, req_count, feed_count, raw_count;
    int req_total, feed_total, start_count, done_count, weights_count, param_count;
    int logits_checked, negative_scores, wide_scores;
    int chain_samples;
    bit vectors_ready, chain_done;
    string data_dir;

    function automatic bit exists(input string path);
        int fd;
        fd=$fopen(path,"r");
        if (fd!=0) $fclose(fd);
        return fd!=0;
    endfunction

    task automatic accept_chain_sample(input int index, input logic signed [7:0] sample);
        if (!CHAIN_MODE || !vectors_ready || index<0 || index>=INPUTS || index!=chain_samples)
            $fatal(1,"P7-I unexpected layer4.1 handoff index=%0d received=%0d",index,chain_samples);
        if ($isunknown(sample) || sample!==fmap_ref[index])
            $fatal(1,"P7-I actual layer4.1 differs from reference at HWC index %0d",index);
        chain_input[index]=sample;
        chain_samples++;
    endtask

    function automatic logic signed [31:0] get_chain_logit(input int class_id);
        if (!CHAIN_MODE || !chain_done || class_id<0 || class_id>=CLASSES)
            $fatal(1,"P7-I classification output unavailable for class %0d",class_id);
        return chain_logits[class_id];
    endfunction

    task automatic load_vectors;
        if (CHAIN_MODE) begin
            if (!$value$plusargs("P7N_HEAD_DATA_DIR=%s",data_dir)) begin
                data_dir="../../../../../reference/p7n_layer4_head/head";
                if (!exists({data_dir,"/fmap.mem"})) data_dir="reference/p7n_layer4_head/head";
            end
        end else if (!$value$plusargs("P7I_HEAD_DATA_DIR=%s",data_dir)) begin
            data_dir="../../../../../reference/p7i_classification_head";
            if (!exists({data_dir,"/fmap.mem"})) data_dir="reference/p7i_classification_head";
        end
        if (!exists({data_dir,"/fmap.mem"}) || !exists({data_dir,"/pooled.mem"}) ||
            !exists({data_dir,"/weights64.mem"}) || !exists({data_dir,"/biases.mem"}) ||
            !exists({data_dir,"/multipliers.mem"}) || !exists({data_dir,"/fc_acc.mem"}) ||
            !exists({data_dir,"/logits.mem"}) || !exists({data_dir,"/top5.mem"}))
            $fatal(1,"P7-I missing reference vectors in %s",data_dir);
        $readmemh({data_dir,"/fmap.mem"},fmap_ref);
        $readmemh({data_dir,"/pooled.mem"},pooled_ref);
        $readmemh({data_dir,"/weights64.mem"},weights);
        $readmemh({data_dir,"/biases.mem"},biases);
        $readmemh({data_dir,"/multipliers.mem"},multipliers);
        $readmemh({data_dir,"/fc_acc.mem"},raw_ref);
        $readmemh({data_dir,"/logits.mem"},logits_ref);
        $readmemh({data_dir,"/top5.mem"},top5_ref);
        vectors_ready=1;
    endtask

    always @(posedge clk) if (rst_n) begin : monitor
        int idx;
        if ($isunknown({busy,done,error}) || error) $fatal(1,"P7-I invalid status frame=%0d",frame);
        if (start) begin
            if (busy || done || start_count!=frame) $fatal(1,"P7-I unexpected start");
            start_count++;
        end
        if (fmap_valid && fmap_ready) fmap_count++;
        if (dut.gap_write) begin
            idx=frame*CHANNELS+pool_count;
            if (pool_count>=CHANNELS || dut.gap_channel_q!==9'(pool_count) ||
                {1'b0,dut.gap_average}!==pooled_ref[idx] || $isunknown(pooled_ref[idx]))
                $fatal(1,"P7-I GAP mismatch frame=%0d channel=%0d got=%0d want=%0d",
                       frame,pool_count,dut.gap_average,pooled_ref[idx]);
            pool_count++;
        end
        if (params_valid && params_ready) begin
            if (group_index!==7'(param_count) || pool_count!=CHANNELS)
                $fatal(1,"P7-I parameters out of order frame=%0d group=%0d",frame,param_count);
            param_count++;
        end
        if (weight_valid && weight_ready) begin
            if (group_index!==7'(weights_count/CHANNELS) || dut.weight_channel!==9'(weights_count%CHANNELS))
                $fatal(1,"P7-I weight write out of order frame=%0d word=%0d",frame,weights_count);
            weights_count++;
        end
        if (dut.pair_req_en) begin
            if (req_count>=CHANNELS/2 || dut.fetch_k_base!==16'(2*req_count) || group_index!==7'(group_count))
                $fatal(1,"P7-I K request out of order frame=%0d group=%0d pair=%0d",frame,group_count,req_count);
            req_count++;
            req_total++;
        end
        if (dut.feed_valid) begin
            idx=2*feed_count;
            if (feed_count>=CHANNELS/2 || dut.k_base!==16'(idx) ||
                dut.act_rsp_valid!==1'b1 || dut.weight_rsp_valid!==2'b11 ||
                dut.act_pair!=={pooled_ref[frame*CHANNELS+idx+1],pooled_ref[frame*CHANNELS+idx]} ||
                dut.weight_pair!=={weights[group_count*CHANNELS+idx+1],weights[group_count*CHANNELS+idx]})
                $fatal(1,"P7-I K response mismatch frame=%0d group=%0d pair=%0d",frame,group_count,feed_count);
            feed_count++;
            feed_total++;
        end
        if (dut.k_done) begin
            if (req_count!=CHANNELS/2 || feed_count!=CHANNELS/2)
                $fatal(1,"P7-I incomplete FC group %0d",group_count);
            for (int lane=0; lane<LANES; lane++) begin
                idx=frame*CLASSES+group_count*LANES+lane;
                if (dut.fc_result[lane*32+:32]!==raw_ref[idx] || $isunknown(raw_ref[idx]))
                    $fatal(1,"P7-I raw FC mismatch frame=%0d class=%0d",frame,group_count*LANES+lane);
                raw_count++;
            end
            req_count=0;
            feed_count=0;
        end
        if (logits_valid && logits_ready) group_count++;
        if (done) begin
            if (group_count!=GROUPS || done_count!=frame) $fatal(1,"P7-I early or repeated done");
            done_count++;
        end
    end

    task automatic send_fmap;
        for (int i=0; i<INPUTS; i++) begin
            @(negedge clk);
            if (i%257==0) begin
                fmap_valid=0;
                @(negedge clk);
            end
            fmap_data=CHAIN_MODE ? chain_input[i] : fmap_ref[frame*INPUTS+i];
            if ($isunknown(fmap_data) || fmap_data[7]) $fatal(1,"P7-I invalid HWC byte %0d",i);
            fmap_valid=1;
            @(posedge clk);
            if (fmap_ready!==1'b1) $fatal(1,"P7-I unexpected fmap stall at byte %0d",i);
        end
        @(negedge clk);
        fmap_valid=0;
    endtask

    task automatic send_group(input int group);
        wait (params_ready===1'b1);
        @(negedge clk);
        if (group_index!==7'(group)) $fatal(1,"P7-I unexpected requested group");
        for (int lane=0; lane<LANES; lane++) begin
            group_bias[lane*32+:32]=biases[group*LANES+lane];
            group_multiplier[lane*32+:32]=multipliers[group*LANES+lane];
            if ($isunknown({group_bias[lane*32+:32],group_multiplier[lane*32+:32]}) ||
                $signed(group_multiplier[lane*32+:32])<=0) $fatal(1,"P7-I invalid FC parameter");
        end
        params_valid=1;
        @(negedge clk);
        params_valid=0;
        // Exercise the parameter latches while the current group is processed.
        group_bias='x;
        group_multiplier='x;
        for (int k=0; k<CHANNELS; k++) begin
            @(negedge clk);
            if (k%97==0) begin
                weight_valid=0;
                @(negedge clk);
            end
            weight_data=weights[group*CHANNELS+k];
            if ($isunknown(weight_data)) $fatal(1,"P7-I missing weight group=%0d k=%0d",group,k);
            weight_valid=1;
            @(posedge clk);
            if (weight_ready!==1'b1) $fatal(1,"P7-I unexpected weight stall");
        end
        @(negedge clk);
        weight_valid=0;
    endtask

    task automatic receive_group(input int group);
        logic [255:0] held_data;
        logic signed [31:0] score;
        int class_id;
        wait (logits_valid===1'b1);
        @(negedge clk);
        held_data=logits_data;
        repeat (1+group%3) begin
            @(posedge clk);
            if (logits_valid!==1'b1 || logits_class_base!==10'(group*LANES) || logits_data!==held_data)
                $fatal(1,"P7-I logits changed under output backpressure");
            @(negedge clk);
        end
        logits_ready=1;
        @(posedge clk);
        if (logits_valid!==1'b1 || logits_class_base!==10'(group*LANES) || logits_data!==held_data)
            $fatal(1,"P7-I invalid score handshake");
        for (int lane=0; lane<LANES; lane++) begin
            class_id=group*LANES+lane;
            score=$signed(logits_data[lane*32+:32]);
            if ($isunknown(score) || score!==logits_ref[frame*CLASSES+class_id])
                $fatal(1,"P7-I logit mismatch frame=%0d class=%0d got=%0d want=%0d",
                       frame,class_id,score,logits_ref[frame*CLASSES+class_id]);
            if (CHAIN_MODE) chain_logits[class_id]=score;
            logits_checked++;
            if (score<0) negative_scores++;
            if (score< -32768 || score>32767) wide_scores++;
            // Incoming class IDs are ascending, so strict comparisons keep the lower ID on ties.
            for (int rank=0; rank<5; rank++) begin
                if (best_class[rank]<0 || score>best_score[rank]) begin
                    for (int j=4; j>rank; j--) begin
                        best_class[j]=best_class[j-1];
                        best_score[j]=best_score[j-1];
                    end
                    best_class[rank]=class_id;
                    best_score[rank]=score;
                    break;
                end
            end
        end
        @(negedge clk);
        logits_ready=0;
    endtask

    initial begin
        rst_n=0; start=0; fmap_valid=0; params_valid=0; weight_valid=0; logits_ready=0;
        fmap_data='0; weight_data='0; group_bias='0; group_multiplier='0;
        frame=0; start_count=0; done_count=0;
        chain_samples=0; vectors_ready=0; chain_done=0;
        load_vectors();
        if (CHAIN_MODE) begin
            $display("INFO: P7-I waiting for %0d actual layer4.1 samples",INPUTS);
            wait (chain_samples==INPUTS);
        end
        repeat (4) @(negedge clk);
        rst_n=1;
        for (frame=0; frame<RUN_FRAMES; frame++) begin
            fmap_count=0; pool_count=0; group_count=0; req_count=0; feed_count=0; raw_count=0;
            req_total=0; feed_total=0; weights_count=0; param_count=0;
            logits_checked=0; negative_scores=0; wide_scores=0;
            for (int rank=0; rank<5; rank++) begin best_class[rank]=-1; best_score[rank]='0; end
            @(negedge clk);
            start=1;
            @(negedge clk);
            start=0;
            send_fmap();
            for (int group=0; group<GROUPS; group++) begin
                send_group(group);
                receive_group(group);
            end
            @(posedge clk);
            if (done!==1'b1 || busy!==1'b0) $fatal(1,"P7-I missing frame done");
            @(negedge clk);
            if (done!==1'b0 || done_count!=frame+1 || fmap_count!=INPUTS || pool_count!=CHANNELS ||
                param_count!=GROUPS || group_count!=GROUPS || weights_count!=GROUPS*CHANNELS ||
                req_total!=GROUPS*CHANNELS/2 || feed_total!=req_total || raw_count!=CLASSES ||
                logits_checked!=CLASSES || negative_scores==0 || (frame==1 && wide_scores==0))
                $fatal(1,"P7-I coverage mismatch frame=%0d",frame);
            for (int rank=0; rank<5; rank++) begin
                if (best_class[rank]!==int'(top5_ref[frame*5+rank]))
                    $fatal(1,"P7-I Top-5 mismatch frame=%0d rank=%0d",frame,rank);
                $display("INFO: P7-I frame=%0d rank=%0d class=%0d logit=%0d",
                         frame,rank+1,best_class[rank],best_score[rank]);
            end
            $display("FRAME PASS: P7-I frame=%0d %0d GAP, %0d FC groups, %0d pair FEED, %0d/%0d logits, Top-5 correct",
                     frame,pool_count,group_count,feed_total,logits_checked,CLASSES);
        end
        if (CHAIN_MODE) chain_done=1;
        else begin
            $display("PASS: P7-I GAP + FC, 2/2 frames, 1024/1024 pooled values, 2000/2000 INT32 logits, Top-1/Top-5 correct");
            $finish;
        end
    end
    initial begin
        if (CHAIN_MODE) wait (chain_samples==INPUTS);
        #20_000_000;
        if (!chain_done) $fatal(1,"P7-I simulation timeout frame=%0d group=%0d",frame,group_count);
    end
endmodule
