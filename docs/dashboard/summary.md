## UART UVM regression: 30/30 runs passing

| Test | Seeds passed | First error |
|---|---|---|
| apb_reg_access_test | 3/3 |  |
| apb_reg_bit_bash_test | 3/3 |  |
| apb_reg_hw_reset_test | 3/3 |  |
| apb_uart_full_test | 3/3 |  |
| apb_uart_random_test | 3/3 |  |
| apb_uart_smoke_test | 3/3 |  |
| uart_error_test | 3/3 |  |
| uart_full_test | 3/3 |  |
| uart_random_test | 3/3 |  |
| uart_smoke_test | 3/3 |  |

| Covergroup | Best |
|---|---|
| baud divider | 100.0 % |
| data patterns | 100.0 % |
| frame format (bits x parity x stop) | 100.0 % |
| register access (reg x dir, responses) | 100.0 % |
| rx error injection | 100.0 % |
| status flags + irq sources | 100.0 % |

| Testplan item | Status |
|---|---|
| UART-TX-01 Transmit every frame format | PASS |
| UART-RX-01 Receive every frame format | PASS |
| UART-BAUD-01 Baud divider range | PASS |
| UART-ERR-01 Parity and framing errors, start-bit glitches | PASS |
| REG-RST-01 Register reset values | PASS |
| REG-RW-01 Read/write bits of CTRL, BAUD and IEN | PASS |
| REG-ERR-01 APB error responses | PASS |
| REG-STAT-01 STATUS flags, RXDATA pop and RX_OVR write-1-to-clear | PASS |
| REG-IRQ-01 Interrupts | PASS |
| SYS-FW-01 Firmware-driven full-duplex traffic | PASS |
| APB-PROT-01 APB3 protocol rules | PASS |
