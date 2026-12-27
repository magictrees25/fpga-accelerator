`timescale 1ns / 1ps

// One outstanding transaction. AXI write address and data can arrive in either order.
module p9b_axi_tile #(parameter integer DDR_INPUT = 0, FULL_LAYER = 0) (
    (* X_INTERFACE_PARAMETER = "ASSOCIATED_BUSIF S_AXI, ASSOCIATED_RESET aresetn" *)
    input logic aclk,
    (* X_INTERFACE_PARAMETER = "POLARITY ACTIVE_LOW" *)
    input logic aresetn,
    (* X_INTERFACE_PARAMETER = "PROTOCOL AXI4LITE, DATA_WIDTH 32, ADDR_WIDTH 32" *)
    input logic [31:0] s_axi_awaddr,
    input logic [2:0] s_axi_awprot,
    input logic s_axi_awvalid,
    output logic s_axi_awready,
    input logic [31:0] s_axi_wdata,
    input logic [3:0] s_axi_wstrb,
    input logic s_axi_wvalid,
    output logic s_axi_wready,
    output logic [1:0] s_axi_bresp,
    output logic s_axi_bvalid,
    input logic s_axi_bready,
    input logic [31:0] s_axi_araddr,
    input logic [2:0] s_axi_arprot,
    input logic s_axi_arvalid,
    output logic s_axi_arready,
    output logic [31:0] s_axi_rdata,
    output logic [1:0] s_axi_rresp,
    output logic s_axi_rvalid,
    input logic s_axi_rready
);
    logic have_aw, have_w, waiting, writing;
    logic [7:0] stall_at;
    logic [15:0] starts, completions, result_reads;
    localparam logic [31:0] IMAGE_ID = FULL_LAYER ? 32'h50394431 :
                                        DDR_INPUT ? 32'h50394331 : 32'h50394231;
    wire stall = stall_at != 0 && starts == stall_at;
    logic [15:0] address;
    logic [31:0] data;
    logic [3:0] strobe;
    logic reg_ready, reg_error;
    logic [31:0] reg_rdata;
    logic skip_ready, busy, done, start_pending;
    logic [14:0] input_count;
    logic input_ready;
    wire available = !waiting && !s_axi_bvalid && !s_axi_rvalid;
    assign s_axi_awready = available && !have_aw;
    assign s_axi_wready = available && !have_w;
    assign s_axi_arready = available && !have_aw && !have_w && !s_axi_awvalid && !s_axi_wvalid;

    // 0x018 selects a one-based stall target (0 disables it).
    // 0x01c identifies the image and 0x060 reports the actual core transactions.
    // P9C writes a packed Tile at 0x064. Reading it returns the accepted word count.
    wire stream = DDR_INPUT && address == 16'h064;
    // Keep the original 0x060 layout for P9B/C. P9D reads wide counters at 0x068.
    wire wide_counts = FULL_LAYER && address == 16'h068;
    wire diagnostic = address == 16'h018 || address == 16'h01c ||
                      address == 16'h060 || wide_counts || stream;
    wire unsupported = (address == 16'h00c || address == 16'h010) ? (data != 0 && data != 4) :
                       (address == 16'h014 && !FULL_LAYER && data != 0 && data != 504);
    wire stream_error = stream && (busy || start_pending || input_ready);
    wire missing_input = DDR_INPUT && address == 16'h000 && !input_ready;
    wire invalid = address[15:10] != 0 ||
                   (writing && (strobe != 4'hf || unsupported || stream_error || missing_input));
    wire input_wr = waiting && writing && stream && !invalid;
    wire reg_req = waiting && !invalid && !diagnostic;
    always_ff @(posedge aclk or negedge aresetn) begin
        if (!aresetn) begin
            have_aw <= 0;
            have_w <= 0;
            waiting <= 0;
            writing <= 0;
            stall_at <= 0;
            address <= 0;
            data <= 0;
            strobe <= 0;
            s_axi_bvalid <= 0;
            s_axi_bresp <= 0;
            s_axi_rvalid <= 0;
            s_axi_rresp <= 0;
            s_axi_rdata <= 0;
        end else begin
            if (s_axi_bvalid && s_axi_bready) s_axi_bvalid <= 0;
            if (s_axi_rvalid && s_axi_rready) s_axi_rvalid <= 0;
            if (s_axi_awvalid && s_axi_awready) begin
                address <= s_axi_awaddr[15:0];
                have_aw <= 1;
            end
            if (s_axi_wvalid && s_axi_wready) begin
                data <= s_axi_wdata;
                strobe <= s_axi_wstrb;
                have_w <= 1;
            end
            if (s_axi_arvalid && s_axi_arready) begin
                address <= s_axi_araddr[15:0];
                writing <= 0;
                waiting <= 1;
            end else if (available && have_aw && have_w) begin
                have_aw <= 0;
                have_w <= 0;
                writing <= 1;
                waiting <= 1;
            end
            if (waiting && (invalid || diagnostic || reg_ready)) begin
                waiting <= 0;
                if (writing) begin
                    s_axi_bvalid <= 1;
                    s_axi_bresp <= 0;
                    if (invalid || (diagnostic && !stream && (address != 16'h018 || busy || starts != 0 || data > 8)) ||
                        (!diagnostic && reg_error))
                        s_axi_bresp <= 2'b10;
                    else if (address == 16'h018) stall_at <= data[7:0];
                end else begin
                    s_axi_rvalid <= 1;
                    s_axi_rresp <= (invalid || (!diagnostic && reg_error)) ? 2'b10 : 2'b00;
                    if (address == 16'h01c) s_axi_rdata <= IMAGE_ID;
                    else if (wide_counts) s_axi_rdata <= {completions, starts};
                    else if (stream) s_axi_rdata <= {17'd0, input_count};
                    else if (address == 16'h018) s_axi_rdata <= {24'd0, stall_at};
                    else if (address == 16'h060) s_axi_rdata <= {result_reads, completions[7:0], starts[7:0]};
                    else s_axi_rdata <= reg_rdata;
                end
            end
        end
    end

    logic start, tile_start, load_req, load_weight_req, load_done, any_overflow;
    logic [1:0] cfg_mode;
    logic [2:0] tile_origin_y, tile_origin_x;
    logic [8:0] tile_channel_base;
    logic [255:0] channel_bias, channel_multiplier, skip_wr_data;
    logic [3:0] load_m_addr, skip_wr_addr;
    logic [2:0] load_c_tile, out_rd_lane_sel;
    logic fmap_wr_en, weight_wr_en, skip_wr_en, out_rd_en;
    logic [15:0] fmap_wr_addr, weight_wr_addr, out_rd_addr;
    logic [7:0] fmap_wr_data;
    logic [63:0] weight_wr_data;
    logic signed [31:0] out_rd_data;
    logic out_rd_valid, out_rd_lane_valid;
    wire clk = aclk;
    wire rst_n = aresetn;

    // Count the core events independently of software register accesses.
    always_ff @(posedge aclk or negedge aresetn) begin
        if (!aresetn) begin
            starts <= 0;
            completions <= 0;
            result_reads <= 0;
        end else begin
            if (start) starts <= starts + 1'b1;
            if (done) completions <= completions + 1'b1;
            if (out_rd_en) result_reads <= result_reads + 1'b1;
        end
    end

    // An accepted start waits until the new shortcut has been loaded.
    always_ff @(posedge aclk or negedge aresetn) begin
        if (!aresetn) start_pending <= 0;
        else if (tile_start) start_pending <= 1;
        else if (start) start_pending <= 0;
    end
    assign start = start_pending && skip_ready;
    p9a_tile_regs regs (
        .clk(aclk), .rst_n(aresetn), .reg_req(reg_req), .reg_write(writing),
        .reg_addr(address[9:0]), .reg_wdata(data), .reg_ready(reg_ready),
        .reg_error(reg_error), .reg_rdata(reg_rdata), .tile_start(tile_start),
        .tile_mode(cfg_mode), .tile_origin_y(tile_origin_y), .tile_origin_x(tile_origin_x),
        .tile_channel_base(tile_channel_base), .tile_bias(channel_bias), .tile_multiplier(channel_multiplier),
        .tile_done(done), .tile_overflow(any_overflow), .tile_rd_en(out_rd_en),
        .tile_rd_addr(out_rd_addr), .tile_rd_lane(out_rd_lane_sel),
        .tile_rd_valid(out_rd_valid), .tile_rd_lane_valid(out_rd_lane_valid), .tile_rd_data(out_rd_data)
    );
    p9b_fixture_loader #(.DDR_INPUT(DDR_INPUT)) loader (.input_data(data), .*);
    fpga_system_top_p8c_layer4_0_block_tile dut (.*);
endmodule
