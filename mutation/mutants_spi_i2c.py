"""
mutants_spi_i2c.py - bugs planted into copies of the SPI and I2C controllers.

Same format as mutants.py (see there for the fields). S* = SPI, I* = I2C.
`decl` is extra code that a bug needs, placed above the line it changes.
Run with:  python3 run_mutation.py --bench spi      (or --bench i2c)
"""

SPI, I2C = [], []


def _add(lst, letter, file, cat, find, repl, kind, desc, nth, equiv, decl=""):
    lst.append(dict(id=f"{letter}{len(lst)+1:02d}", cat=cat, file=file, find=find, repl=repl,
                    kind=kind, desc=desc, nth=nth, equiv=equiv, decl=decl))


def spi(cat, find, repl, kind, desc, nth=0, equiv=False):
    _add(SPI, "S", "spi_controller.sv", cat, find, repl, kind, desc, nth, equiv)


def i2c(cat, find, repl, kind, desc, nth=0, equiv=False, decl=""):
    _add(I2C, "I", "i2c_controller.sv", cat, find, repl, kind, desc, nth, equiv, decl)


# Categories (chart labels)
TIME, CLK = "Bit timing", "Clock mode / edges"
DATA, CFG = "Data path / bit order", "Config capture"
FSM, HS   = "FSM / control flow", "Handshake / responses"
RST       = "Reset values"
STST      = "START / STOP"
ACK       = "ACK / NACK"
ARB       = "Arbitration / bus busy"
STR       = "Clock stretching"

# SPI
TICK  = "(div_cnt == div_q - 8'd1)"
LAST  = "5'(2 * len_q - 1)"
SEL   = "~(4'b0001 << cs_sel)"
ALIGN = "align(tx_data, lsb_q, len_q)"
spi(TIME, TICK, "(div_cnt == div_q)", "expr", "every half-period is one clock too long")
spi(TIME, TICK, "(div_cnt == ((div_q == 8'd1) ? 8'd0 : div_q - 8'd2))", "expr", "half-period one clock short (except at divider 1)")
spi(TIME, TICK, "(div_cnt[5:0] == 6'(div_q - 8'd1))", "expr", "divider compares only 6 bits (wrong above 64)")
spi(TIME, "if (tick) state <= IDLE;", "state <= IDLE;", "stmt", "no minimum chip-select-high time")
spi(CLK, "(edge_cnt[0] == cpha_q)", "(edge_cnt[0] != cpha_q)", "expr", "samples and shifts on the wrong edges")
spi(CLK, "(edge_cnt[0] == cpha_q)", "(edge_cnt[0] == 1'b0)", "expr", "always samples on the leading edge (CPHA ignored)")
spi(CLK, "if (first) sclk <= cpol;", "if (first) sclk <= 1'b0;", "stmt", "SCLK always idles low (CPOL ignored)")
spi(CLK, "!last_edge", "(!last_edge && div_q != 8'd1)", "expr", "MOSI stuck when running at the fastest clock")
spi(CLK, "!last_edge", "1'b1", "expr", "CPHA=0: MOSI changes once more after the last bit", equiv=True)
spi(DATA, "d[15 - i]", "d[i]", "expr", "LSB-first words are not mirrored before sending")
spi(DATA, "d[15 - i]", "d[i]", "expr", "received LSB-first words are not mirrored back", nth=1)
spi(DATA, "r >> (5'd16 - len)", "r >> (5'd15 - len)", "expr", "received LSB-first word is one bit off")
spi(DATA, "d << (5'd16 - len)", "d << 8", "expr", "MSB-first alignment is only right for 8-bit words")
spi(DATA, "rx_sh    <= '0;", "rx_sh    <= rx_sh;", "stmt", "receive register not cleared: old bits above a short word", nth=1)
spi(DATA, "rx_sh <= {rx_sh[14:0], miso};", "rx_sh <= {rx_sh[14:0], mosi};", "stmt", "receives its own MOSI")
spi(FSM, LAST, "5'(2 * len_q - 3)", "expr", "every word is one bit short")
spi(FSM, LAST, "((len_q == 5'd16) ? 5'd29 : 5'(2 * len_q - 1))", "expr", "16-bit words lose their last bit")
spi(FSM, "last_q   <= tx_last;", "last_q   <= 1'b1;", "stmt", "chip select released after every word")
spi(FSM, "if (last_q) begin", "if (1'b0) begin", "cond", "chip select never released")
spi(FSM, SEL, "~(4'b0001 << cs_sel[0])", "expr", "chip selects 2 and 3 never used")
spi(FSM, SEL, "~(4'b0011 << cs_sel)", "expr", "two chip selects at once")
spi(CFG, "first ? cpha : cpha_q", "cpha", "expr", "later words of a frame use the live CPHA pin")
spi(CFG, ALIGN, "align(tx_data, lsb_first, len_q)", "expr", "later words of a frame use the live bit-order pin")
spi(CFG, ALIGN, "align(tx_data, lsb_q, word_len)", "expr", "later words of a frame use the live length pin")
spi(CFG, "unalign(rx_sh, lsb_q, len_q)", "unalign(rx_sh, lsb_first, len_q)", "expr", "received word uses the live bit-order pin")
spi(HS, "(state == IDLE) || (state == NEXT)", "(state == IDLE) || (state == NEXT) || (state == GAP)", "expr", "ready during the gap: words offered then are lost")
spi(HS, "rx_valid <= 1'b1;", "rx_valid <= last_q;", "stmt", "only the last word of a frame is reported")
spi(HS, "rx_valid <= 1'b0;", "rx_valid <= rx_valid && (state == GAP);", "stmt", "rx_valid stays high during the gap", nth=1)
spi(RST, "cs_n     <= 4'hF;", "cs_n     <= 4'hE;", "stmt", "chip select 0 low during reset")
spi(RST, "state    <= IDLE;", "state    <= GAP;", "stmt", "busy during reset")

# I2C
ITICK = "run && (cnt == div_q - 16'd1)"
RUN   = "(phase != 3'd2) || scl_s"
DOUT  = "!read_q && !sh[7]"
NACK  = "!read_q && sda_s"
ONE   = "!read_q && bit_idx != 4'd8 && sh[7]"
i2c(TIME, ITICK, "run && (cnt == div_q)", "expr", "every phase is one clock too long")
i2c(TIME, ITICK, "run && (cnt == div_q - 16'd2)", "expr", "every phase is one clock too short")
i2c(CFG, "div_q <= clk_div;", "div_q <= 16'd8;", "stmt", "clk_div ignored")
i2c(STR, RUN, "1'b1", "expr", "clock stretching ignored")
i2c(STR, RUN, "(phase != 3'd2) || scl_s || (bit_idx == 4'd8)", "expr", "clock stretching ignored in the ACK bit")
i2c(DATA, "{sh[6:0], sda_s}", "{sda_s, sh[7:1]}", "expr", "shifts the wrong way")
i2c(DATA, DOUT, "!sh[7]", "expr", "pulls SDA while the target is sending")
i2c(DATA, DOUT, "!read_q && !sh[6]", "expr", "sends the wrong bit of the byte")
i2c(DATA, "rsp_data  <= sh;", "rsp_data  <= {sh[6:0], sda_s};", "stmt", "response data shifted by one")
i2c(FSM, "if (bit_idx == 4'd8) begin", "if (bit_idx == 4'd7) begin", "cond", "byte ends without an ACK bit")
i2c(CFG, "stop_q  <= cmd_stop;", "stop_q  <= stop_q || cmd_stop;", "stmt", "after the first STOP every byte gets one")
i2c(ACK, NACK, "1'b0", "expr", "target's NACK never seen")
i2c(ACK, NACK, "sda_s", "expr", "our own NACK on a read counts as an error")
i2c(ACK, "read_q && !nack_q", "read_q", "expr", "last read byte is ACKed instead of NACKed")
i2c(ACK, "read_q && !nack_q", "1'b0", "expr", "read bytes are never ACKed")
i2c(ACK, "read_q && !nack_q", "!nack_q", "expr", "ACKs its own written bytes")
i2c(ACK, "(stop_q || got_nack)", "stop_q", "expr", "no automatic STOP after a NACK")
i2c(STST, "phase <= 3'd2;", "phase <= 3'd3;", "stmt", "START from idle comes one phase early")
i2c(STST, "state <= cmd_start ? START : BITS;", "state <= BITS;", "stmt", "repeated START never sent")
i2c(STST, "sda_low <= 1'b0;", "sda_low <= sda_low;", "stmt", "repeated START does not release SDA (it is released already)", equiv=True)
i2c(STST, "sda_low <= 1'b1;", "begin sda_low <= 1'b1; phase <= 3'd5; end", "stmt", "START hold time is only one phase")
i2c(STST, "sda_low <= 1'b1;", "sda_low <= sda_low;", "stmt", "STOP does not pull SDA low first", nth=1)
i2c(STST, "scl_low <= 1'b0;", "begin scl_low <= 1'b0; phase <= 3'd3; end", "stmt", "STOP set-up time is only one phase", nth=2)
i2c(ARB, "if (sending_one && !sda_s) begin", "if (1'b0) begin", "cond", "lost arbitration never noticed in a byte")
i2c(ARB, "if (!sda_s) begin", "if (1'b0) begin", "cond", "lost arbitration never noticed during START")
i2c(ARB, ONE, "!read_q && bit_idx < 4'd7 && sh[7]", "expr", "lost arbitration missed on the R/W bit")
i2c(ARB, ONE, "bit_idx != 4'd8 && sh[7]", "expr", "a 0 from the target looks like a lost arbitration")
i2c(ARB, "(state == IDLE && !bus_busy)", "(state == IDLE)", "expr", "starts while another controller has the bus")
i2c(ARB, "if (scl_s && scl_d && sda_d != sda_s) bus_busy <= sda_d;", "if (scl_s && scl_d && sda_d) bus_busy <= !sda_s;", "stmt", "bus-busy flag also cleared by a data bit that is 1")
i2c(HS, "rsp_valid <= 1'b1;", "rsp_valid <= !stop_q;", "stmt", "no response for a byte that ends with a STOP")
i2c(HS, "arb_lost <= 1'b1;", "begin arb_lost <= 1'b1; rsp_valid <= 1'b1; end", "stmt", "lost arbitration also gives a response", nth=1)
i2c(RST, "scl_low   <= 1'b0;", "scl_low   <= 1'b1;", "stmt", "SCL pulled low during reset")
i2c(RST, "bus_busy <= 1'b1;", "bus_busy <= 1'b0;", "stmt", "bus counted as free after reset (#13)")
i2c(ARB, ONE, "!read_q && bit_idx != 4'd8 && sh[7] && addr_byte", "expr", "lost arbitration only noticed in the address byte",
    decl="""  logic addr_byte;
  always_ff @(posedge clk)
    if (state == START) addr_byte <= 1'b1;
    else if (rsp_valid) addr_byte <= 1'b0;
""")
i2c(ARB, "32'(quiet) == FREE_CLKS", "32'(quiet) == FREE_CLKS / 8", "expr", "quiet bus counted as free too soon")
i2c(ARB, "(bus_busy && scl_s && sda_s) ? quiet + 1'b1 : '0", "(bus_busy && scl_s && sda_s) ? quiet + 1'b1 : quiet", "expr", "quiet time added up over several bits")
i2c(ARB, "32'(quiet) == FREE_CLKS", "1'b0", "expr", "bus never free again without a STOP")
