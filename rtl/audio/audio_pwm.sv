// audio_pwm.sv
// Written by: Ryan Paradine
// References:
//  - https://digilent.com/reference/programmable-logic/nexys-a7/reference-manual
//  - https://gbdev.io/pandocs/single.html#audio-overview
//  - siren.sv, wail.sv, tone.sv and dac_if.sv from Lab 5
//
// Description: This is the audio output stage. It turns the APU's sound levels into the two outputs the board can use
//
// AI Disclosure: GenAI was used to complete the module definition and for troubleshooting.

module audio_pwm #(
    // The siren sweeps at clk / 2^WAIL_BITS = 47.7 Hz.
    parameter int WAIL_BITS = 21
)(
    input  logic       clk,         // 100 MHz system clock

    // Mono PWM output for the board's amplifier
    input  logic [8:0] level,       // Sound level (0 - 511)
    output logic       pwm,         // PWM pin

    // Stereo output for a Pmod DAC
    input  logic [8:0] level_l,     // Left sound level from the APU (0 - 480)
    input  logic [8:0] level_r,     // Right sound level from the APU (0 - 480)
    input  logic       test_tone,   // 1 = play the siren test tone instead of the game
    output logic       dac_mclk,    // Master clock to the DAC (12.5 MHz)
    output logic       dac_lrck,    // Left/right word clock (48.83 kHz, low = left)
    output logic       dac_sclk,    // Serial bit clock (1.5625 MHz)
    output logic       dac_sdin     // Serial data to the DAC
);

    // PWM for the on-board amplifier
    logic [8:0] cnt = 9'd0;

    always_ff @(posedge clk) begin
        cnt <= cnt + 9'd1;
        pwm <= (cnt < level);
    end

    // Pmod DAC timing taken from siren.sv
    localparam logic [13:0] LO_TONE    = 14'd344;     // Lower limit of the siren = 256 Hz
    localparam logic [13:0] HI_TONE    = 14'd687;     // Upper limit of the siren = 512 Hz
    localparam logic [7:0]  WAIL_SPEED = 8'd8;        // Sets the wailing speed

    logic [20:0] tcount = '0;

    always_ff @(posedge clk) tcount <= tcount + 21'd1;


    assign dac_mclk = ~tcount[2];       // DAC master clock (12.5 MHz)
    assign dac_lrck =  tcount[10];      // Audio sampling rate (48.83 kHz), also the left/right clock
    assign dac_sclk =  tcount[5];       // Serial data clock (1.5625 MHz)


    logic shift_ce, load_l, load_r;
    assign shift_ce = (tcount[5:0]  == 6'h3F);
    assign load_l   = (tcount[10:0] == 11'h03F);
    assign load_r   = (tcount[10:0] == 11'h43F);


    logic sample_ce, wclk_ce;
    assign sample_ce = (tcount[10:0] == 11'h7FF);
    assign wclk_ce   = &tcount[WAIL_BITS-1:0];


    // Siren test tone
    logic [13:0] curr_pitch = '0;           // Current wailing pitch
    logic        updn       = 1'b1;         // 1 while the pitch is rising, 0 while it is falling

    // Taken from wail.sv: moves the pitch by WAIL_SPEED on every wail step. It counts up until
    // it reaches HI_TONE, then down until it reaches LO_TONE, then up again. The direction is
    // picked first so the step that reaches a limit already heads the other way.
    always_ff @(posedge clk) begin
        if (wclk_ce) begin
            if (curr_pitch >= HI_TONE) begin
                updn       <= 1'b0;
                curr_pitch <= curr_pitch - {6'b000000, WAIL_SPEED};
            end else if (curr_pitch <= LO_TONE) begin
                updn       <= 1'b1;
                curr_pitch <= curr_pitch + {6'b000000, WAIL_SPEED};
            end else if (updn) begin
                curr_pitch <= curr_pitch + {6'b000000, WAIL_SPEED};
            end else begin
                curr_pitch <= curr_pitch - {6'b000000, WAIL_SPEED};
            end
        end
    end

    // Triangle wave generator taken from tone.sv
    logic [15:0]        count = '0;         // Current phase of the waveform
    logic [1:0]         quad;               // Quadrant of the phase (0 - 3)
    logic signed [15:0] index;              // Position inside the current quadrant (0 - 16383)
    logic signed [15:0] siren_data;         // Signed triangle wave, -16383 to +16383

    always_ff @(posedge clk) begin
        if (sample_ce) count <= count + {2'b00, curr_pitch};
    end

    assign quad  = count[15:14];                      // Splits the phase into 4 quadrants
    assign index = $signed({2'b00, count[13:0]});     // 14-bit position inside the quadrant

    always_comb begin
        case (quad)
            2'b00:   siren_data = index;                  // 1st quadrant: 0 up to +16383
            2'b01:   siren_data = 16'sd16383 - index;     // 2nd quadrant: +16383 down to 0
            2'b10:   siren_data = -index;                 // 3rd quadrant: 0 down to -16383
            default: siren_data = index - 16'sd16383;     // 4th quadrant: -16383 up to 0
        endcase
    end

    // Pmod DAC (samples)
    logic signed [15:0] data_l, data_r;

    assign data_l = test_tone ? siren_data : $signed({1'b0, level_l, 6'b000000});
    assign data_r = test_tone ? siren_data : $signed({1'b0, level_r, 6'b000000});

    // Pmod DAC parallel to serial taken from dac_if.sv
    logic [15:0] sreg = 16'h0000;

    always_ff @(posedge clk) begin
        if (shift_ce) begin
            if (load_l)      sreg <= data_l;                // Load the LEFT sample
            else if (load_r) sreg <= data_r;                // Load the RIGHT sample
            else             sreg <= {sreg[14:0], 1'b0};    // Shift one bit left
        end
    end

    // The bit going to the DAC is the MSB of the shift register
    assign dac_sdin = sreg[15];

endmodule
