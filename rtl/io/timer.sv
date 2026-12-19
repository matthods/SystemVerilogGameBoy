// timer.sv
// Written by: Ryan Paradine and Matthew Hodorowski
// References:
//  - https://gbdev.io/pandocs/single.html#timer-and-divider-registers
//  - https://gbdev.io/pandocs/single.html#interrupt-sources
//
// Description: The DIV, TIMA, TMA and TAC timer registers. TIMA counts at a selectable rate, reloads from TMA and raises an interrupt when it overflows.
//
// AI Disclosure: GenAI was used to provide guidance with TMA and TIMA implementation and for general troubleshooting.

module timer (
    input logic clk,
    input logic rst,          // Synchronous, active high
    input logic tick,         // One-clock pulse per machine cycle

    // Bus
    input  logic       sel,          // Address is 0xFF04 - 0xFF07
    input  logic [1:0] reg_addr,     // Address bits [1:0]
    input  logic       we,           // CPU is writing this cycle
    input  logic [7:0] wdata,
    output logic [7:0] rdata,        // Valid one cycle after the select

    // Interrupt 
    output logic timer_irq     // One-clock pulse on TIMA overflow
);

    // Register addresses (FF04 - FF07)
    localparam logic [1:0] REG_DIV = 2'd0, REG_TIMA = 2'd1, REG_TMA = 2'd2, REG_TAC  = 2'd3;

    // DIV is the top 8 bits of a free-running counter, TIMA counts up, TMA is TIMA's reload value, and TAC sets the speed
    logic [13:0] counter;            // DIV is counter[13:6]
    logic [7:0]  tima, tma;
    logic [2:0]  tac;

    // A write to one of the timer registers
    logic write;
    assign write = sel && we;

    // TIMA increments on each falling edge of one counter bit, gated by the
    // enable. Like real hardware, clearing DIV or changing TAC can therefore
    // cause an extra count.
    logic count_bit, count_bit_q, tima_inc;

    // Picks the counter bit that sets TIMA's speed (TAC bits 1:0), and gates it with the enable (TAC bit 2)
    always_comb begin
        case (tac[1:0])
            2'b00:   count_bit = counter[7];
            2'b01:   count_bit = counter[1];
            2'b10:   count_bit = counter[3];
            default: count_bit = counter[5];
        endcase
        count_bit &= tac[2];
    end

    // TIMA counts on a falling edge of the selected bit
    assign tima_inc = count_bit_q && !count_bit;

    // Updates the counter, TIMA, and the register writes, and raises the interrupt when TIMA overflows
    always_ff @(posedge clk) begin
        if (rst) begin
            counter     <= 14'd0;
            count_bit_q <= 1'b0;
            tima        <= 8'h00;
            tma         <= 8'h00;
            tac         <= 3'b000;
            timer_irq   <= 1'b0;
        end else begin
            count_bit_q <= count_bit;
            timer_irq   <= 1'b0;

            if (write && reg_addr == REG_DIV) counter <= 14'd0;
            else if (tick) counter <= counter + 14'd1;

            // A CPU write to TIMA wins over a count in the same cycle
            if (write && reg_addr == REG_TIMA) begin
                tima <= wdata;
            end else if (tima_inc) begin
                if (tima == 8'hFF) begin
                    tima      <= tma;
                    timer_irq <= 1'b1;
                end else begin
                    tima <= tima + 8'd1;
                end
            end

            // Confirm this produces expected behavior
            if (write && reg_addr == REG_TMA) tma <= wdata;
            if (write && reg_addr == REG_TAC) tac <= wdata[2:0];
        end
    end

    // Register readback (one cycle latency)
    always_ff @(posedge clk) begin
        if (!sel) begin
            rdata <= 8'hFF;
        end else begin
            case (reg_addr)
                REG_DIV:  rdata <= counter[13:6];
                REG_TIMA: rdata <= tima;
                REG_TMA:  rdata <= tma;
                default:  rdata <= {5'b11111, tac};     // Unused bits read as 1
            endcase
        end
    end

endmodule
