`timescale 1ns / 1ps

module tb_p8b_requant_pipeline;
    localparam int STAGES=5;
    localparam logic signed [31:0] MAX_I32=32'sh7fffffff, MIN_I32=32'sh80000000;
    localparam logic signed [31:0] ONE_Q24=32'sd16777216, HALF_Q24=32'sd8388608;
    logic clk=0;
    always #5 clk=~clk;
    logic rst_n, in_valid, in_residual_en, in_relu_en, out_valid, out_overflow;
    logic signed [31:0] in_acc, in_bias, in_multiplier, in_skip, out_data;
    requant_branch_p8b dut (.*);

    bit [STAGES-1:0] expected_valid='0;
    logic [32:0] expected[0:STAGES-1];
    logic signed [31:0] last_data;
    int issued=0, checked=0, flushed=0, overflows=0;
    int hit_zero=0, hit_max=0;

    // Independent reference: round the unsigned magnitude, then restore sign.
    function automatic logic [32:0] reference_value(
        input logic signed [31:0] acc,bias,multiplier,skip,
        input bit residual_en,relu_en
    );
        logic signed [65:0] biased,product,mag,rounded,result;
        biased=66'($signed(acc))+66'($signed(bias));
        product=biased*66'($signed(multiplier));
        mag=product<0 ? -product : product;
        rounded=(mag+66'sd8388608) >>> 24;
        result=(product<0 ? -rounded : rounded)+
               (residual_en ? 66'($signed(skip)) : 66'sd0);
        if (relu_en) begin
            if (result<0) return {1'b0,32'd0};
            if (result>127) return {1'b0,32'd127};
        end
        return {!relu_en && (result< -66'sd2147483648 || result>66'sd2147483647),result[31:0]};
    endfunction

    task automatic send(
        input logic signed [31:0] acc,bias,multiplier,skip,
        input bit residual_en,relu_en
    );
        @(negedge clk);
        in_valid=1;
        in_acc=acc; in_bias=bias; in_multiplier=multiplier; in_skip=skip;
        in_residual_en=residual_en; in_relu_en=relu_en;
    endtask

    always @(posedge clk or negedge rst_n) begin : scoreboard
        if (!rst_n) begin
            flushed+=$countones(expected_valid);
            expected_valid='0;
            last_data='0;
            #1;
            if ({out_valid,out_overflow,out_data}!==34'd0)
                $fatal(1,"P8-B reset did not clear visible outputs");
        end else begin
            for (int i=STAGES-1; i>0; i--) expected[i]=expected[i-1];
            expected_valid={expected_valid[STAGES-2:0],in_valid};
            if (in_valid) begin
                expected[0]=reference_value(in_acc,in_bias,in_multiplier,in_skip,in_residual_en,in_relu_en);
                issued++;
            end
            #1;
            if (out_valid!==expected_valid[STAGES-1])
                $fatal(1,"P8-B unexpected valid at output %0d",checked);
            if (out_valid) begin
                if ({out_overflow,out_data}!==expected[STAGES-1])
                    $fatal(1,"P8-B result %0d got=%08h/%b expected=%08h/%b",checked,
                           out_data,out_overflow,expected[STAGES-1][31:0],expected[STAGES-1][32]);
                checked++;
                if (out_overflow) overflows++;
                if (out_data==0) hit_zero++;
                if (out_data==127) hit_max++;
                last_data=out_data;
            end else if (out_overflow!==1'b0 || out_data!==last_data)
                $fatal(1,"P8-B output changed during a valid bubble");
        end
    end

    initial begin
        rst_n=0; in_valid=0; in_acc=0; in_bias=0; in_multiplier=0; in_skip=0;
        in_residual_en=0; in_relu_en=0;
        repeat (4) @(negedge clk);
        rst_n=1;
        for (int offset=-1; offset<=1; offset++) begin
            send(1,0,HALF_Q24+offset,0,0,0);
            send(-1,0,HALF_Q24+offset,0,0,0);
            send(3,0,HALF_Q24+offset,0,0,0);
            send(-3,0,HALF_Q24+offset,0,0,0);
        end
        send(-17,0,ONE_Q24,18,1,1);
        send(127,0,ONE_Q24,-1,1,1);
        send(126,0,ONE_Q24,100,1,1);
        send(-19,0,ONE_Q24,127,0,1);
        send(MAX_I32,0,ONE_Q24,0,0,0);
        send(MIN_I32,0,ONE_Q24,0,0,0);
        send(MAX_I32,1,ONE_Q24,0,0,0);
        send(MIN_I32,-1,ONE_Q24,0,0,0);
        send(MAX_I32,MAX_I32,MAX_I32,MAX_I32,1,0);
        send(MIN_I32,MIN_I32,MAX_I32,MIN_I32,1,0);
        send(MAX_I32,MAX_I32,MAX_I32,MIN_I32,1,1);
        send(MIN_I32,MIN_I32,MAX_I32,MAX_I32,1,1);
        @(negedge clk); in_valid=0;
        repeat (STAGES) @(negedge clk);
        send(17,0,ONE_Q24,0,0,0);
        send(-3,0,ONE_Q24,0,0,0);
        send(9,0,ONE_Q24,-4,1,1);
        @(negedge clk); rst_n=0; in_valid=0;
        repeat (3) @(negedge clk);
        rst_n=1;
        for (int i=0; i<2048; i++) begin
            if (i%11==4) begin
                @(negedge clk);
                in_valid=0;
            end
            send($signed($urandom()),$signed($urandom()),$signed($urandom() & 32'h7fffffff),
                 $signed($urandom()),i[0],i[1]);
        end
        @(negedge clk); in_valid=0;
        repeat (STAGES+2) @(negedge clk);
        if (checked!=2072 || issued!=checked+flushed || flushed!=3 ||
            overflows<4 || hit_zero==0 || hit_max==0)
            $fatal(1,"P8-B incomplete coverage: checked=%0d issued=%0d flushed=%0d overflow=%0d",
                   checked,issued,flushed,overflows);
        $display("PASS: P8-B requant pipeline, %0d vectors, 5 stages, signed ties, saturation, overflow and reset flush",checked);
        $finish;
    end

    initial begin
        #100_000;
        $fatal(1,"P8-B requant test timeout");
    end
endmodule
