<#
.SYNOPSIS
    Loads a Game Boy ROM into the FPGA over the USB cable, with no Vivado rebuild.

.DESCRIPTION
    Sends the ROM file to the board's serial port. The ROM loader inside the FPGA
    (rtl/io/rom_loader.sv) stores it in the cartridge ROM memory, then restarts the
    Game Boy so the new game starts by itself. It takes about a second.

    The FPGA must already be programmed with a bitstream that contains the loader.

    WHAT THE DESIGN CAN RUN
      ROM size   up to 256 KB (16 banks of 16 KB); the board has no room for more.
      Chips      none (32 KB games), MBC1, MBC3 (with clock), MBC5.
      RAM        up to 32 KB of cartridge RAM. A game that wants more shares the
                 first 32 KB. Not supported: MBC2 and other chips; the game loads but
                 will probably not run properly.
    The design reads the chip type and RAM size from the ROM header itself, and the
    cartridge RAM is cleared every time a game is loaded. (Nothing is kept across
    power-off yet: there are no battery saves.)

.PARAMETER Rom
    Path to the .gb file.

.PARAMETER Port
    The serial port of the board, for example COM5. If you leave it out, the script
    uses the only serial port on the PC. If there are several, it lists them.
    (Device Manager > Ports shows the board as "USB Serial Port (COMx)".)

.PARAMETER Baud
    Serial speed. It must match the FPGA design: 1000000 with a 100 MHz clock.

.PARAMETER DumpTo
    Do not use the serial port. Write the exact bytes the script would send (the
    5-byte header followed by the ROM) to this file and stop. The simulation
    (sim/tb_gb_top_loader_file.sv) feeds such a file to the design.

.EXAMPLE
    scripts\loadgame.ps1 roms\tetris.gb

.EXAMPLE
    scripts\loadgame.ps1 roms\tetris.gb -Port COM5

.NOTES
    If PowerShell refuses to run the script, use:
    powershell -ExecutionPolicy Bypass -File scripts\loadgame.ps1 roms\tetris.gb
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [string]$Rom,

    [string]$Port,

    [int]$Baud = 1000000,

    [int]$TimeoutSec = 10,

    [string]$DumpTo
)

$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------
# 1. Read the ROM and show what it is
# ---------------------------------------------------------------
if (-not (Test-Path -LiteralPath $Rom -PathType Leaf)) {
    throw "ROM file not found: $Rom"
}
$romPath = (Resolve-Path -LiteralPath $Rom).Path
[byte[]]$data = [System.IO.File]::ReadAllBytes($romPath)
$len = $data.Length

if ($len -lt 0x150) {
    throw "$romPath is only $len bytes, too small to be a Game Boy ROM."
}
$maxBytes = 262144      # ROM_BANKS * 16 KB in rtl/gb_top.sv
if ($len -gt $maxBytes) {
    throw ("{0} is {1:N0} bytes. The design has room for {2:N0} bytes (256 KB) of ROM." -f $romPath, $len, $maxBytes)
}

# The ROM header: title at 0134-0143, cartridge type at 0147, ROM size code at 0148
$title = ''
for ($i = 0x134; $i -le 0x143; $i++) {
    $b = $data[$i]
    if ($b -ge 0x20 -and $b -le 0x7E) { $title += [char]$b }
}
$cartType = [int]$data[0x147]
$sizeCode = [int]$data[0x148]
$ramCode  = [int]$data[0x149]

$typeNames = @{
    0x00 = 'ROM only'
    0x08 = 'ROM+RAM'
    0x09 = 'ROM+RAM+battery'
    0x01 = 'MBC1'
    0x02 = 'MBC1+RAM'
    0x03 = 'MBC1+RAM+battery'
    0x05 = 'MBC2'
    0x06 = 'MBC2+battery'
    0x0F = 'MBC3+timer+battery'
    0x10 = 'MBC3+timer+RAM+battery'
    0x11 = 'MBC3'
    0x12 = 'MBC3+RAM'
    0x13 = 'MBC3+RAM+battery'
    0x19 = 'MBC5'
    0x1A = 'MBC5+RAM'
    0x1B = 'MBC5+RAM+battery'
    0x1C = 'MBC5+rumble'
    0x1D = 'MBC5+rumble+RAM'
    0x1E = 'MBC5+rumble+RAM+battery'
}
if ($typeNames.ContainsKey($cartType)) {
    $typeText = $typeNames[$cartType]
} else {
    $typeText = ('unknown type 0x{0:X2}' -f $cartType)
}

Write-Host ("ROM:   {0} ({1:N0} bytes)" -f (Split-Path -Leaf $romPath), $len)
Write-Host ("Title: {0}" -f $title)
Write-Host ("Type:  {0}" -f $typeText)

# Chips the design implements: none, MBC1, MBC3, MBC5
$supported = ($cartType -eq 0x00) -or (($cartType -ge 0x01) -and ($cartType -le 0x03)) -or
             (($cartType -ge 0x0F) -and ($cartType -le 0x13)) -or (($cartType -ge 0x19) -and ($cartType -le 0x1E))
if (-not $supported) {
    Write-Warning ("This design has no {0} chip. The game will load, but it will probably not run properly." -f $typeText)
}
if ($ramCode -eq 0x04) {
    Write-Warning "This game has 128 KB of cartridge RAM. The design has 32 KB, so the banks are shared."
}

if ($sizeCode -le 8) {
    $expected = 32768 -shl $sizeCode
    if ($expected -ne $len) {
        Write-Warning ("The header says {0:N0} bytes but the file is {1:N0} bytes." -f $expected, $len)
    }
}

# ---------------------------------------------------------------
# The bytes that go over the cable: A5 5A, the size as 3 bytes (high byte
# first), then the ROM.
# ---------------------------------------------------------------
$header = [byte[]]@(
    0xA5, 0x5A,
    (($len -shr 16) -band 0xFF),
    (($len -shr 8) -band 0xFF),
    ($len -band 0xFF)
)

if ($DumpTo) {
    $stream = New-Object byte[] ($header.Length + $len)
    [Array]::Copy($header, 0, $stream, 0, $header.Length)
    [Array]::Copy($data, 0, $stream, $header.Length, $len)
    [System.IO.File]::WriteAllBytes($DumpTo, $stream)
    Write-Host ("Wrote the {0:N0} bytes that would be sent to {1}" -f $stream.Length, $DumpTo)
    return
}

# ---------------------------------------------------------------
# 2. Find and open the serial port
# ---------------------------------------------------------------
if (-not $Port) {
    $ports = @([System.IO.Ports.SerialPort]::GetPortNames())
    if ($ports.Count -eq 0) {
        throw "No serial (COM) ports found. Is the board plugged in and switched on?"
    }
    if ($ports.Count -gt 1) {
        throw ("Several serial ports found: {0}. Choose one with -Port, for example: -Port {1}" -f ($ports -join ', '), $ports[0])
    }
    $Port = $ports[0]
}

$sp = New-Object System.IO.Ports.SerialPort -ArgumentList $Port, $Baud, ([System.IO.Ports.Parity]::None), 8, ([System.IO.Ports.StopBits]::One)
$sp.Handshake    = [System.IO.Ports.Handshake]::None
$sp.ReadTimeout  = $TimeoutSec * 1000
$sp.WriteTimeout = 10000

try {
    $sp.Open()
} catch {
    throw ("Could not open {0}: {1}`nIs another program (a terminal, for example) using the port?" -f $Port, $_.Exception.Message)
}

# ---------------------------------------------------------------
# 3. Send the ROM
#    Protocol: A5 5A, the size as 3 bytes (high byte first), then the data.
#    The FPGA answers 'K' (0x4B) when everything is stored, or 'E' (0x45) if it
#    refuses the size.
# ---------------------------------------------------------------
try {
    $sp.DiscardInBuffer()

    $timer = [System.Diagnostics.Stopwatch]::StartNew()
    $sp.Write($header, 0, $header.Length)

    # A refusal comes back right after the header
    Start-Sleep -Milliseconds 100
    if ($sp.BytesToRead -gt 0) {
        $early = $sp.ReadByte()
        if ($early -eq 0x45) {
            throw ("The FPGA refused the ROM: {0:N0} bytes is more than the ROM memory in the design can hold." -f $len)
        }
    }

    $chunk = 4096
    for ($off = 0; $off -lt $len; $off += $chunk) {
        $n = [Math]::Min($chunk, $len - $off)
        $sp.Write($data, $off, $n)
        $percent = [int](100 * ($off + $n) / $len)
        Write-Progress -Activity "Loading $title" -Status ("{0}%" -f $percent) -PercentComplete $percent
    }
    Write-Progress -Activity "Loading $title" -Completed

    # Wait for the FPGA to say it has stored everything
    $ack = -1
    try {
        $ack = $sp.ReadByte()
    } catch [System.TimeoutException] {
        throw "No answer from the FPGA within $TimeoutSec seconds. Is the board programmed with the design that contains the ROM loader (gb_top)?"
    }

    $timer.Stop()

    if ($ack -eq 0x4B) {
        Write-Host ("Loaded {0:N0} bytes in {1:N1} s. The Game Boy has restarted with the new game." -f $len, $timer.Elapsed.TotalSeconds) -ForegroundColor Green
    } elseif ($ack -eq 0x45) {
        throw "The FPGA refused the ROM (too large for its ROM memory, or empty)."
    } else {
        throw ("Unexpected answer from the FPGA: 0x{0:X2}" -f $ack)
    }
}
finally {
    if ($sp.IsOpen) { $sp.Close() }
    $sp.Dispose()
}