using System;
using System.Collections;

namespace BeefEmu.GB;

// Small self checks (--gbselftest). Expected values are derived by hand from the SM83 flag rules.
static class GbSelfTest
{
	static int sFail;
	static int sPass;

	static void Check(bool ok, StringView name)
	{
		if (ok) sPass++; else sFail++;
		Console.WriteLine($"  {ok ? "PASS" : "FAIL"}  {name}");
	}

	static void CheckEq(int actual, int expected, StringView name)
	{
		bool ok = actual == expected;
		if (ok) sPass++; else sFail++;
		if (ok) Console.WriteLine($"  PASS  {name}"); else Console.WriteLine($"  FAIL  {name} (got {actual:X}, expected {expected:X})");
	}

	// 32 KiB * banks ROM filled with the bank number (16 KiB bank index in every byte), header at $100
	static uint8[] MakeRom(int banks16k, int cartType, int ramCode, uint8[] code)
	{
		var rom = new uint8[banks16k * 16384];
		for (int i < rom.Count) rom[i] = (uint8)(i / 16384);
		for (int i < 0x50) rom[0x100 + i] = 0;
		rom[0x147] = (uint8)cartType;
		rom[0x148] = 0;
		rom[0x149] = (uint8)ramCode;
		if (code != null) for (int i < code.Count) rom[0x100 + i] = code[i];
		return rom;
	}

	static Gb Boot(uint8[] rom)
	{
		let gb = new Gb();
		String err = scope .();
		if (!gb.LoadRom(Span<uint8>(rom), err)) { Console.WriteLine($"load: {err}"); }
		gb.Power();
		return gb;
	}

	static void Run(Gb gb, int count)
	{
		for (int i < count) gb.mCpu.Instruction();
	}

	static void CpuTests()
	{
		Console.WriteLine("SM83 flags");
		// DAA after ADD: 0x15 + 0x27 = 0x3C -> 0x42
		var rom = MakeRom(2, 0, 0, scope uint8[](0x3e, 0x15, 0xc6, 0x27, 0x27));
		var gb = Boot(rom);
		Run(gb, 3);
		CheckEq(gb.mCpu.mA, 0x42, "DAA 15+27 = 42");
		CheckEq(gb.mCpu.mF, 0x00, "DAA 15+27 flags");
		delete gb; delete rom;

		// 0x99 + 0x01 = 0x9A -> DAA = 0x00 with carry, zero
		rom = MakeRom(2, 0, 0, scope uint8[](0x3e, 0x99, 0xc6, 0x01, 0x27));
		gb = Boot(rom);
		Run(gb, 3);
		CheckEq(gb.mCpu.mA, 0x00, "DAA 99+01 = 00");
		CheckEq(gb.mCpu.mF, 0x90, "DAA 99+01 flags Z C");
		delete gb; delete rom;

		// subtraction: 0x42 - 0x15 = 0x2D (H set), N set -> DAA 0x27
		rom = MakeRom(2, 0, 0, scope uint8[](0x3e, 0x42, 0xd6, 0x15, 0x27));
		gb = Boot(rom);
		Run(gb, 3);
		CheckEq(gb.mCpu.mA, 0x27, "DAA 42-15 = 27");
		CheckEq(gb.mCpu.mF & 0x40, 0x40, "DAA keeps N");
		delete gb; delete rom;

		// SCF; LD A,FF; ADC A,00 -> A=00, Z H C set (F = 0xB0)
		rom = MakeRom(2, 0, 0, scope uint8[](0x37, 0x3e, 0xff, 0xce, 0x00));
		gb = Boot(rom);
		Run(gb, 3);
		CheckEq(gb.mCpu.mA, 0x00, "ADC FF+0+C = 00");
		CheckEq(gb.mCpu.mF, 0xb0, "ADC FF+0+C flags Z H C");
		delete gb; delete rom;

		// ADC 0x0F + 0x00 + C = 0x10 (H only)
		rom = MakeRom(2, 0, 0, scope uint8[](0x37, 0x3e, 0x0f, 0xce, 0x00));
		gb = Boot(rom);
		Run(gb, 3);
		CheckEq(gb.mCpu.mA, 0x10, "ADC 0F+0+C = 10");
		CheckEq(gb.mCpu.mF, 0x20, "ADC 0F+0+C flags H");
		delete gb; delete rom;

		// SCF; LD A,00; SBC A,00 -> FF, N H C (F = 0x70)
		rom = MakeRom(2, 0, 0, scope uint8[](0x37, 0x3e, 0x00, 0xde, 0x00));
		gb = Boot(rom);
		Run(gb, 3);
		CheckEq(gb.mCpu.mA, 0xff, "SBC 00-0-C = FF");
		CheckEq(gb.mCpu.mF, 0x70, "SBC 00-0-C flags N H C");
		delete gb; delete rom;

		// SCF; LD A,10; SBC A,0F -> 10-0F-1 = 0 -> Z N H (F = 0xE0), no C
		rom = MakeRom(2, 0, 0, scope uint8[](0x37, 0x3e, 0x10, 0xde, 0x0f));
		gb = Boot(rom);
		Run(gb, 3);
		CheckEq(gb.mCpu.mA, 0x00, "SBC 10-0F-C = 00");
		CheckEq(gb.mCpu.mF, 0xe0, "SBC 10-0F-C flags Z N H");
		delete gb; delete rom;

		// LD SP,00FF; ADD SP,+1 -> 0100, H C (F = 0x30), Z cleared
		rom = MakeRom(2, 0, 0, scope uint8[](0x31, 0xff, 0x00, 0xe8, 0x01));
		gb = Boot(rom);
		Run(gb, 2);
		CheckEq(gb.mCpu.mSp, 0x0100, "ADD SP,+1 result");
		CheckEq(gb.mCpu.mF, 0x30, "ADD SP,+1 flags H C");
		delete gb; delete rom;

		// LD SP,0FFF; ADD SP,-1 (0xFF) -> 0FFE, H C
		rom = MakeRom(2, 0, 0, scope uint8[](0x31, 0xff, 0x0f, 0xe8, 0xff));
		gb = Boot(rom);
		Run(gb, 2);
		CheckEq(gb.mCpu.mSp, 0x0ffe, "ADD SP,-1 result");
		CheckEq(gb.mCpu.mF, 0x30, "ADD SP,-1 flags H C");
		delete gb; delete rom;

		// LD SP,1000; LD HL,SP-1 -> 0FFF, flags: (00 + FF) no C, (0+F) no H
		rom = MakeRom(2, 0, 0, scope uint8[](0x31, 0x00, 0x10, 0xf8, 0xff));
		gb = Boot(rom);
		Run(gb, 2);
		CheckEq(gb.mCpu.HL, 0x0fff, "LD HL,SP-1 result");
		CheckEq(gb.mCpu.mF, 0x00, "LD HL,SP-1 flags none");
		delete gb; delete rom;

		// ADD A,A with 0x88: 0x110 -> 0x10, H C
		rom = MakeRom(2, 0, 0, scope uint8[](0x3e, 0x88, 0x87));
		gb = Boot(rom);
		Run(gb, 2);
		CheckEq(gb.mCpu.mA, 0x10, "ADD A,A 88+88");
		CheckEq(gb.mCpu.mF, 0x30, "ADD A,A flags H C");
		delete gb; delete rom;
	}

	static void MapperTests()
	{
		Console.WriteLine("Cartridge boards");
		// MBC1, 128 KiB (8 banks): write bank 5 to $2000, bank 0 selects 1
		var rom = MakeRom(8, 0x01, 0, null);
		var gb = Boot(rom);
		CheckEq(gb.mCart.Read(0x4000, 0xff), 1, "MBC1 default bank 1");
		gb.mCart.Write(0x2000, 5);
		CheckEq(gb.mCart.Read(0x4000, 0xff), 5, "MBC1 bank 5");
		gb.mCart.Write(0x2000, 0);
		CheckEq(gb.mCart.Read(0x4000, 0xff), 1, "MBC1 bank 0 -> 1");
		gb.mCart.Write(0x2000, 0x17); // 5 bits: 0x17 = 23 -> mirrored in 8 banks = 7
		CheckEq(gb.mCart.Read(0x4000, 0xff), 7, "MBC1 bank 23 mirrors to 7");
		CheckEq(gb.mCart.Read(0x0000, 0xff), 0, "MBC1 fixed bank 0");
		delete gb; delete rom;

		// MBC5, 8 banks: low byte at $2000, 9th bit at $3000
		rom = MakeRom(8, 0x19, 0, null);
		gb = Boot(rom);
		gb.mCart.Write(0x2000, 3);
		CheckEq(gb.mCart.Read(0x4000, 0xff), 3, "MBC5 bank 3");
		gb.mCart.Write(0x2000, 0);
		CheckEq(gb.mCart.Read(0x4000, 0xff), 0, "MBC5 bank 0 selectable");
		gb.mCart.Write(0x3000, 1);
		gb.mCart.Write(0x2000, 2);
		CheckEq(gb.mCart.Read(0x4000, 0xff), 2, "MBC5 bank 0x102 mirrors to 2");
		delete gb; delete rom;

		// MBC3: bank 6, RAM bank + RTC latch registers
		rom = MakeRom(8, 0x13, 2, null);
		gb = Boot(rom);
		gb.mCart.Write(0x2000, 6);
		CheckEq(gb.mCart.Read(0x4000, 0xff), 6, "MBC3 bank 6");
		gb.mCart.Write(0x0000, 0x0a);
		gb.mCart.Write(0xa000, 0x5a);
		CheckEq(gb.mCart.Read(0xa000, 0xff), 0x5a, "MBC3 RAM write/read");
		delete gb; delete rom;

		// MBC2: 4-bit RAM
		rom = MakeRom(4, 0x06, 0, null);
		gb = Boot(rom);
		gb.mCart.Write(0x0000, 0x0a);
		gb.mCart.Write(0xa000, 0x3c);
		CheckEq(gb.mCart.Read(0xa000, 0xff), 0xfc, "MBC2 RAM keeps low nibble, high reads 1");
		gb.mCart.Write(0x0100, 3);
		CheckEq(gb.mCart.Read(0x4000, 0xff), 3, "MBC2 ROM bank via bit 8 of the address");
		delete gb; delete rom;
	}

	// bit-bangs the MBC7 EEPROM interface like Kirby Tilt 'n' Tumble does
	static void EepromBit(Gb gb, int bit)
	{
		gb.mCart.Write(0xa080, (uint8)(0x80 | (bit << 1)));        // CS=1 CLK=0 DI
		gb.mCart.Write(0xa080, (uint8)(0x80 | 0x40 | (bit << 1))); // CLK=1
	}

	static void EepromBits(Gb gb, int value, int count)
	{
		for (int i = count - 1; i >= 0; i--) EepromBit(gb, (value >> i) & 1);
	}

	static void EepromTests()
	{
		Console.WriteLine("MBC7 EEPROM + accelerometer");
		var rom = MakeRom(4, 0x22, 0, null);
		// Kirby Tilt 'n' Tumble identification: label "KIRBY TNT", serial "KTNE", CGB flag
		String lbl = "KIRBY TNT";
		for (int i < lbl.Length) rom[0x134 + i] = (uint8)lbl[i];
		String ser = "KTNE";
		for (int i < 4) rom[0x13f + i] = (uint8)ser[i];
		rom[0x143] = 0xc0;
		var gb = Boot(rom);
		CheckEq((int)gb.mCart.mInfo.eepromSize, 256, "KIRBY TNT EEPROM size 256");
		Check(gb.mCgb, "CGB flag selects CGB mode");

		gb.mCart.Write(0x0000, 0x0a);
		gb.mCart.Write(0x4000, 0x40);

		// EWEN: 1 00 11xxxxxx (93LC56 x16: 8 address bits)
		EepromBits(gb, 1, 1); EepromBits(gb, 0, 2); EepromBits(gb, 0xc0, 8);
		gb.mCart.Write(0xa080, 0x00); // CS low ends the command
		// WRITE addr 5 = BEEF
		EepromBits(gb, 1, 1); EepromBits(gb, 1, 2); EepromBits(gb, 5, 8); EepromBits(gb, 0xbeef, 16);
		gb.mCart.Write(0xa080, 0x00);
		// READ addr 5
		EepromBits(gb, 1, 1); EepromBits(gb, 2, 2); EepromBits(gb, 5, 8);
		int value = 0;
		for (int i < 16)
		{
			EepromBit(gb, 0);
			value = (value << 1) | (gb.mCart.Read(0xa080, 0xff) & 1);
		}
		CheckEq(value, 0xbeef, "EEPROM write then read back");

		// accelerometer latch: 0x55 at $a000 resets, 0xaa at $a010 latches axis
		gb.mCart.mAxisX = 100 << 8;
		gb.mCart.mAxisY = -50 << 8;
		gb.mCart.Write(0xa000, 0x55);
		gb.mCart.Write(0xa010, 0xaa);
		int x = gb.mCart.Read(0xa020, 0xff) | ((int)gb.mCart.Read(0xa030, 0xff) << 8);
		int y = gb.mCart.Read(0xa040, 0xff) | ((int)gb.mCart.Read(0xa050, 0xff) << 8);
		CheckEq(x, 0x81d0 - 100, "accelerometer X = Center - 100");
		CheckEq(y, 0x81d0 + 50, "accelerometer Y = Center + 50");
		delete gb; delete rom;
	}

	// DMG pipeline: code fills tile 0 with color 3 and loops; the background must turn dark.
	static void DmgRenderTest()
	{
		Console.WriteLine("DMG boot state and rendering");
		// LD HL,8000; LD A,FF; LD B,16; L: LD (HL+),A; DEC B; JR NZ,L; JR -2
		var rom = MakeRom(2, 0, 0, scope uint8[](0x21, 0x00, 0x80, 0x3e, 0xff, 0x06, 0x10, 0x22, 0x05, 0x20, 0xfc, 0x18, 0xfe));
		var gb = Boot(rom);
		Check(!gb.mCgb, "header without CGB flag boots as DMG");
		CheckEq(gb.mCpu.AF, 0x01b0, "DMG post-boot AF");
		CheckEq(gb.mCpu.HL, 0x014d, "DMG post-boot HL");
		uint32 light = gb.mPpu.mDmgPalette[0];
		uint32 dark = gb.mPpu.mDmgPalette[3];
		gb.RunFrame();
		gb.RunFrame();
		gb.RunFrame();
		Check(gb.mPpu.mFrame[80 + 72 * 160] == dark, "background tile written by the program is drawn (dark)");
		Check(gb.mPpu.mFrame[0] == dark, "corner pixel dark");
		Check(light != dark, "palette sanity");
		// the vblank interrupt flag is set at the first frame end (IME is off: stays pending)
		Check(gb.mCpu.Raised(GbCpu.IrqVblank), "VBlank interrupt flag raised");
		delete gb; delete rom;
	}

	public static int Run()
	{
		sFail = 0; sPass = 0;
		CpuTests();
		MapperTests();
		EepromTests();
		DmgRenderTest();
		Console.WriteLine($"{sPass} passed, {sFail} failed");
		Console.Out.Flush();
		return sFail == 0 ? 0 : 1;
	}
}
