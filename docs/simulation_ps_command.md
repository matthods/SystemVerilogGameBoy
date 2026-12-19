## Powershell command layout to run test bench file 
 
 ./simulate.ps1 tb_gb_top_ppu.sv ..\rtl\gb_pkg.sv ..\rtl\gb_top.sv ..\rtl\io\io_temp.sv ..\rtl\video\vga_test_pattern.sv ..\rtl\cpu\cpu.sv ..\rtl\video\vga_timing.sv ..\rtl\bus\bus_system.sv ..\rtl\cpu\decoder.sv ..\rtl\cpu\regfile.sv ..\rtl\cpu\alu.sv ..\rtl\bus\bus_decoder.sv ..\rtl\bus\cart_rom.sv ..\rtl\bus\wram.sv ..\rtl\bus\vram.sv ..\rtl\bus\hram.sv ..\rtl\io\interrupt_ctrl.sv ..\rtl\io\io_router.sv ..\rtl\ppu\ppu.sv

 # Remove io_temp.sv when io is complete