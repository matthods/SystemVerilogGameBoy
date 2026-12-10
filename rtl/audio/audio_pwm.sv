// audio_pwm.sv
// Turns a level (0 - 511) into a pulse-width-modulated pin. The Nexys A7's
// audio output is a low-pass filter and amplifier fed by this pin, so the
// filter averages the pulses back into a voltage.
//
// The pin is high for `level` clocks out of every 512: a carrier of
// 100 MHz / 512 = 195 kHz, well above hearing.

module audio_pwm (
    input  logic       clk,
    input  logic [8:0] level,
    output logic       pwm
);

    logic [8:0] cnt = 9'd0;

    always_ff @(posedge clk) begin
        cnt <= cnt + 9'd1;
        pwm <= (cnt < level);
    end

endmodule
