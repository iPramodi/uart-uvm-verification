# The SPI and I2C testbenches

Two more controllers, each with its own small UVM bench built the same way as the UART one
(interface → items → agents → scoreboard and coverage → tests). Read `README.md` and the UART
bench first; this page only explains what is different.

```bash
cd sim
./run_verilator.sh spi_smoke_test 1        # builds tb_top_spi (obj_spi/)
./run_verilator.sh i2c_full_test 3         # builds tb_top_i2c (obj_i2c/)
```

## SPI: `rtl/spi_controller.sv`, `tb/spi/`

**The design.** An SPI controller with all four CPOL/CPHA modes, MSB or LSB first, 4 to 16-bit
words, a clock divider of 1 to 255, four chip selects and multi-word frames (`tx_last=0` keeps
the chip select low). It sends on MOSI and receives on MISO at the same time.

```
 spi_host_agent                                 spi_dev_agent
 sqr -> drv --config, tx_data/valid--> [DUT] --sclk, mosi, cs_n--> drv (plays the device)
        mon <--accepted words, rx_valid--|  <------miso------------|  mon (decodes the bus)
         | ap_req      | ap_rsp                              ap_word |      | ap_frame
         +-------------+------------> spi_scoreboard <---------------+------+
```

| File | What it does |
|---|---|
| `spi_if.sv` | Pins and 7 assertions (one chip select at most, SCLK rests at CPOL, idle in reset, ...) |
| `spi_items.svh` | `spi_frame` (one chip-select frame), `spi_dev_item` (the device's answer), `spi_word` (what a monitor saw) |
| `spi_host_agent.svh` | Driver: sets the format, hands over the words. It can **scramble the config pins** once the frame has started, because the DUT must use the values it captured |
| `spi_dev_agent.svh` | Driver: a reactive device. MISO carries the right bit only when it has to, and the **wrong bit at all other times**, so sampling one clock early or late fails. Monitor: decodes each word and measures set-up, half-period, hold and gap |
| `spi_env.svh` | Scoreboard (MOSI, MISO, chip select, words per frame), 4 covergroups, environment |
| `spi_tests.svh` | `spi_smoke_test`, `spi_random_test`, `spi_reset_test` (reset in the middle of a word), `spi_full_test` (sweeps all 104 mode x order x length formats) |

## I2C: `rtl/i2c_controller.sv`, `tb/i2c/`

**The design.** An I2C controller driven by byte commands: START or repeated START, write or read
one byte, ACK or NACK, STOP. It supports clock stretching, sends a STOP by itself after a NACK,
and handles arbitration when a second controller is on the bus.

```
 i2c_host_agent                              i2c_bus_agent
 sqr -> drv --commands--> [DUT] ==scl, sda== tgt_drv  (target: ACKs, sends bytes, stretches)
        mon <--responses---|         ||      riv_drv  (rival controller: fights for the bus)
         | ap_cmd | ap_rsp           ||===== mon      (START/byte/STOP events, timing)
         +--------+---> i2c_scoreboard <------+
```

The bus is open drain: every driver can only pull a line low. `i2c_if` builds the wires from the
three drivers, so two of them really can collide.

| File | What it does |
|---|---|
| `i2c_if.sv` | Command pins, the two wires, 10 assertions |
| `i2c_items.svh` | `i2c_xfer` (address + data bytes), `i2c_tgt_item` (data, NACK, stretching), `i2c_riv_item` (where to attack), `i2c_ev` (what a monitor saw) |
| `i2c_host_agent.svh` | Driver: turns a transfer into commands and reacts like software: stops at a NACK, tries again after a lost arbitration |
| `i2c_bus_agent.svh` | Target device, **rival controller** and the bus monitor, which checks every low, high, set-up and hold time |
| `i2c_env.svh` | Scoreboard: each command predicts the bus events, each byte on the bus predicts the response. A NACK or a lost arbitration changes the prediction. 4 covergroups |
| `i2c_tests.svh` | `i2c_smoke_test` (register reads), `i2c_random_test`, `i2c_arb_test`, `i2c_reset_test`, `i2c_full_test` |

**Arbitration in one paragraph.** Two controllers may start together. Both put their address on
SDA and both listen. Because a 0 wins on an open-drain line, the one that sends a 1 but sees a 0
has lost and must let go at once; the winner never notices. The rival copies the DUT's address, and
in a write also its data, up to a random bit and flips that bit, so either side can lose, at any bit
of any byte. Each time the rival wins, the DUT must have pulsed `arb_lost`, and it may do that only
on a bit where it sent a 1 and the rival pulled SDA low.

**When is the bus free?** From a STOP on. After a reset the controller may have missed a START, and
another controller can disappear without a STOP. So the bus also counts as free once both lines have
been high for `FREE_CLKS` clocks (default 5000, 50 us at 100 MHz as in SMBus; 300 in the bench).
`i2c_reset_test` resets the controller while the rival carries on, and in some transfers the rival
leaves without a STOP.

## Behind APB registers: `spi_apb_top.sv`, `i2c_apb_top.sv`

Both controllers also come with a register block (map in the header of each file) and an interrupt
line. The bench is the one above with software in the place of the host driver: `spi_if` and `i2c_if`
look at the wires between registers and controller, so the monitors, scoreboards, coverage and
assertions are reused, and the APB agent comes from the UART bench.

| File (`tb/spi/`, same names in `tb/i2c/`) | What it does |
|---|---|
| `spi_reg_model.svh` | The register model |
| `spi_apb_env.svh` | Register scoreboard (read data, PSLVERR, irq on every transfer), 2 covergroups, environment |
| `spi_apb_tests.svh` | The firmware sequence and two tests: `spi_apb_reg_test` (reset values, bit bash, random access, refused writes, an error case, a read on the clock on which new data arrives) and `spi_apb_full_test` (register checks, then random traffic by polling and by interrupt) |

**A dead I2C transfer.** Software may write the next command while a byte is still on the bus. If that
byte gets a NACK or loses arbitration, the transfer is over, and the waiting command must not go out
as the first byte of a new one. The register block throws it away and refuses new commands until
software has cleared the flag. In `i2c_apb_full_test` this happens more than 100 times per run.

## Results (Verilator 5.054, seeds 1-3)

All 39 runs pass (13 tests x 3 seeds), and `spi_full_test` and `i2c_full_test` bring all 8
covergroups to 100 %. `i2c_reset_test` does the same for the ninth: who was on the bus at the reset.
The register covergroups (2 per controller) reach 100 % in `spi_apb_full_test` and `i2c_apb_full_test`.

| Mutation testing (seed 1) | Bugs planted | Caught | Cannot be seen at the pins |
|---|---|---|---|
| SPI controller | 30 | 29 | 1 |
| I2C controller | 37 | 36 | 1 |

The first I2C campaign missed two real bugs, and each led to a new check:

* **The controller pulled SDA while the target was sending.** The bus carries the AND of both, and
  the scoreboard compared the response with the bus, so both were wrong in the same way. The
  monitor now records who pulls SDA, and the controller must stay off it when the target sends.
* **A lost arbitration during START went unnoticed**, because the DUT then lost a few bits later
  anyway. An assertion now forbids a START after somebody else's.

Resetting the controller while the rival is on the bus found a bug in the design itself: after a
reset it took the bus for free and sent a START into the rival's transfer (issue #13).

Run them again with `python3 mutation/run_mutation.py --bench spi` (or `i2c`). The bugs are listed
in `mutation/mutants_spi_i2c.py`, the results in `mutation/results/spi/` and `i2c/`.

## Formal proofs

`spi_prove` and `i2c_prove` in [`../formal/`](../formal/README.md) prove both controllers for every
mode, word length and divider, any data and a reset at any moment. For I2C everything the others do
on the bus is free as well. Among the rules: no SCLK edge while no device is selected, SDA moves
while SCL is released only for START and STOP, and after a lost arbitration both lines are let go.

## Known limits

* SPI: controller only (no device-side RTL), one data line each way (no dual/quad SPI).
* I2C: 7-bit addresses, controller only. The controller does not follow another controller that
  runs a faster clock (full clock synchronisation), and does not check arbitration on the ACK bit
  of a read. It cannot free a bus on which a target holds SDA low (nine extra clocks).
* The register blocks hold one word each way. Software that is too slow loses a received word or
  response, and only the overrun flag shows it.
* The bit bash sequence skips CTRL and DIV, which refuse some values. Random writes with read back cover them.
