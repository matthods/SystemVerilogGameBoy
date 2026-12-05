
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [string]$Testbench,

    [Parameter(Mandatory = $true, Position = 1, ValueFromRemainingArguments = $true)]
    [string[]]$SourceFiles
)

$ErrorActionPreference = "Stop"

# Automatically generate simulation names
$SimulationName = [System.IO.Path]::GetFileNameWithoutExtension($Testbench)
$SnapshotName = "${SimulationName}_sim"

Write-Host "`n=== Compiling SystemVerilog Files ===" -ForegroundColor Cyan

& xvlog -sv $SourceFiles $Testbench

if ($LASTEXITCODE -ne 0) {
    throw "Compilation failed!"
}

Write-Host "`n=== Elaborating $SimulationName ===" -ForegroundColor Cyan

& xelab $SimulationName -s $SnapshotName

if ($LASTEXITCODE -ne 0) {
    throw "Elaboration failed!"
}

Write-Host "`n=== Running $SnapshotName ===" -ForegroundColor Cyan

& xsim $SnapshotName -runall

if ($LASTEXITCODE -ne 0) {
    throw "Simulation failed!"
}

Write-Host "`n=== Simulation Complete ===" -ForegroundColor Green
