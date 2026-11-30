// Copyright (c) 2004-2025 ares team, Near et al.
// Licensed under the ISC license; see ../../LICENSE-ares.txt.
// Port of ares/sfc/cartridge (+ the parts of mia/medium/super-famicom.cpp that analyse a ROM image and
// ares/System/Super Famicom/boards.bml for the plain boards): LoROM / HiROM / ExLoROM / ExHiROM, optional battery RAM.
// Coprocessor boards (DSP-n, Super FX, SA-1, S-DD1, SPC7110, Cx4, ...) are not implemented yet.
using System;
using System.IO;
using System.Collections;

namespace BeefEmu.SFC;

class SfcCartridge
{
	Sfc mSys;
	public SfcMemory mRom = new .() ~ delete _;
	public SfcMemory mRam = new .() ~ delete _;
	public String mTitle = new .() ~ delete _;
	public String mBoard = new .() ~ delete _;
	public bool mPal;
	public bool mBattery;

	uint32 mHeader;
	List<uint8> mImage = new .() ~ delete _;

	public this(Sfc sys) { mSys = sys; }

	uint8 B(uint32 offset) => mImage[(int)(mHeader + offset)];

	uint32 ScoreHeader(uint32 address)
	{
		int32 score = 0;
		if ((uint32)mImage.Count < address + 0x50) return 0;

		uint32 mapMode = (uint32)mImage[(int)address + 0x25] & ~0x10U; // ignore FastROM bit
		uint32 complement = (uint32)mImage[(int)address + 0x2c] | ((uint32)mImage[(int)address + 0x2d] << 8);
		uint32 checksum = (uint32)mImage[(int)address + 0x2e] | ((uint32)mImage[(int)address + 0x2f] << 8);
		uint32 resetVector = (uint32)mImage[(int)address + 0x4c] | ((uint32)mImage[(int)address + 0x4d] << 8);
		if (resetVector < 0x8000) return 0; // $00:0000-7fff is never ROM data

		uint32 opIdx = (address & ~0x7fffU) | (resetVector & 0x7fff);
		if (opIdx >= (uint32)mImage.Count) return 0;
		uint8 opcode = mImage[(int)opIdx]; // first instruction executed

		// most likely opcodes
		if (opcode == 0x78 || opcode == 0x18 || opcode == 0x38 || opcode == 0x9c || opcode == 0x4c || opcode == 0x5c) score += 8;

		// plausible opcodes
		if (opcode == 0xc2 || opcode == 0xe2 || opcode == 0xad || opcode == 0xae || opcode == 0xac || opcode == 0xaf
			|| opcode == 0xa9 || opcode == 0xa2 || opcode == 0xa0 || opcode == 0x20 || opcode == 0x22) score += 4;

		// implausible opcodes
		if (opcode == 0x40 || opcode == 0x60 || opcode == 0x6b || opcode == 0xcd || opcode == 0xec || opcode == 0xcc) score -= 4;

		// least likely opcodes
		if (opcode == 0x00 || opcode == 0x02 || opcode == 0xdb || opcode == 0x42 || opcode == 0xff) score -= 8;

		if (checksum + complement == 0xffff) score += 4;

		if (address == 0x7fb0 && mapMode == 0x20) score += 2;
		if (address == 0xffb0 && mapMode == 0x21) score += 2;

		return score < 0 ? 0 : (uint32)score;
	}

	public bool Load(List<uint8> data, String error)
	{
		mImage.Clear();
		mImage.AddRange(data);

		if ((mImage.Count & 0x7fff) == 512)
		{
			// remove header if present
			mImage.RemoveRange(0, 512);
		}

		// ignore images too small to be valid
		if (mImage.Count < 0x8000)
		{
			error.AppendF("ROM too small ({} bytes)", mImage.Count);
			return false;
		}

		uint32 loRom = ScoreHeader(0x7fb0);
		uint32 hiRom = ScoreHeader(0xffb0);
		uint32 exLoRom = ScoreHeader(0x407fb0);
		uint32 exHiRom = ScoreHeader(0x40ffb0);
		if (exLoRom != 0) exLoRom += 4;
		if (exHiRom != 0) exHiRom += 4;

		if (loRom >= hiRom && loRom >= exLoRom && loRom >= exHiRom) mHeader = 0x7fb0;
		else if (hiRom >= exLoRom && hiRom >= exHiRom) mHeader = 0xffb0;
		else if (exLoRom >= exHiRom) mHeader = 0x407fb0;
		else mHeader = 0x40ffb0;

		if ((uint32)mImage.Count < mHeader + 0x50)
		{
			error.Set("cannot find a valid cartridge header");
			return false;
		}

		// title (ASCII only)
		mTitle.Clear();
		for (uint32 n < 0x15)
		{
			uint8 x = B(0x10 + n);
			if (x >= 0x20 && x <= 0x7e) mTitle.Append((char8)x);
		}
		mTitle.Trim();

		// region
		uint8 region = B(0x29);
		mPal = !(region == 0x00 || region == 0x01 || region == 0x0b || region == 0x0d || region == 0x0f || region == 0x10);

		uint32 mapMode = B(0x25);
		uint32 typeLo = (uint32)B(0x26) & 15;
		uint32 typeHi = (uint32)B(0x26) >> 4;
		uint32 subType = B(0x0f);

		String mode = scope .();
		if (mapMode == 0x20 || mapMode == 0x30) mode.Set("LOROM");
		if (mapMode == 0x21 || mapMode == 0x31) mode.Set("HIROM");
		if (mapMode == 0x22 || mapMode == 0x32) mode.Set("SDD1");
		if (mapMode == 0x23 || mapMode == 0x33) mode.Set("SA1");
		if (mapMode == 0x25 || mapMode == 0x35) mode.Set("EXHIROM");
		if (mapMode == 0x2a || mapMode == 0x3a) mode.Set("SPC7110");

		// many games will store an extra title character, overwriting the map mode; ExLoROM lacks a mapping mode value
		if (mode.IsEmpty)
		{
			if (mHeader == 0x7fb0) mode.Set("LOROM");
			if (mHeader == 0xffb0) mode.Set("HIROM");
			if (mHeader == 0x407fb0) mode.Set("EXLOROM");
			if (mHeader == 0x40ffb0) mode.Set("EXHIROM");
		}

		// some ExLoROM titles have mode = LOROM, let's fix that
		if (mode == "LOROM" && mHeader == 0x407fb0) mode.Set("EXLOROM");

		String prefix = scope .();
		if (typeLo >= 3)
		{
			if (typeHi == 0x0) prefix.Set("NEC");
			if (typeHi == 0x1) prefix.Set("GSU");
			if (typeHi == 0x2) prefix.Set("OBC1");
			if (typeHi == 0x3) prefix.Set("SA1");
			if (typeHi == 0x4) prefix.Set("SDD1");
			if (typeHi == 0xe && typeLo == 3) prefix.Set("GB");
			if (typeHi == 0xf && (typeLo == 5 || typeLo == 9) && subType == 0) prefix.Set("SPC7110");
			if (typeHi == 0xf && subType == 1) prefix.Set("EXNEC");
			if (typeHi == 0xf && subType == 2) prefix.Set("ARM");
			if (typeHi == 0xf && subType == 0x10) prefix.Set("HITACHI");
		}

		if (!prefix.IsEmpty || mode == "SDD1" || mode == "SA1" || mode == "SPC7110")
		{
			error.AppendF("cartridge uses a coprocessor ({}{}) which is not implemented yet", prefix, mode == "SA1" || mode == "SDD1" || mode == "SPC7110" ? mode : StringView(""));
			return false;
		}

		uint32 ramSize = 0;
		{
			uint32 rs = B(0x28);
			if (rs != 0) ramSize = (uint32)((1 << (int)(((rs - 1) & 7) + 1)) << 10);
		}
		uint32 expRam = 0;
		if (B(0x2a) == 0x33)
		{
			uint32 rs = (uint32)B(0x0d) & 7;
			if (rs != 0) expRam = 1024U << (int)rs;
		}
		let ramTotal = ramSize != 0 ? ramSize : expRam;

		mBoard.Set(mode);
		if (ramSize != 0 || expRam != 0) mBoard.Append("-RAM");
		uint32 romSize = (uint32)mImage.Count;
		if (mBoard == "LOROM-RAM" && romSize <= 0x200000) mBoard.Append("#A");

		mBattery = typeLo == 2 || typeLo == 5 || typeLo == 6;

		// memory
		mRom.Allocate(romSize);
		Internal.MemCpy(mRom.mData, mImage.Ptr, romSize);
		mRom.mWritable = false;
		mRam.Reset();
		if (ramTotal != 0)
		{
			mRam.Allocate(ramTotal, 0xff);
			mRam.mWritable = true;
		}
		return true;
	}

	public void LoadSave(StringView path)
	{
		if (mRam.mSize == 0) return;
		var data = scope List<uint8>();
		if (File.ReadAll(path, data) case .Ok)
		{
			let n = Math.Min((uint32)data.Count, mRam.mSize);
			Internal.MemCpy(mRam.mData, data.Ptr, n);
		}
	}

	public void SaveSave(StringView path)
	{
		if (mRam.mSize == 0 || !mBattery) return;
		File.WriteAll(path, Span<uint8>(mRam.mData, (int)mRam.mSize));
	}

	void MapRam(StringView addr, uint32 mask)
	{
		mSys.mBus.Map(new (a, d) => mRam.Read(a, d), new (a, d) => mRam.Write(a, d), addr, mRam.mSize, 0, mask);
	}

	// Cartridge::loadCartridge(): maps ROM/RAM according to the board (boards.bml)
	public void MapBoard()
	{
		let bus = mSys.mBus;
		BusRead romR = new (a, d) => mRom.Read(a, d);
		BusWrite romW = new (a, d) => mRom.Write(a, d);

		bool hasRam = mRam.mSize != 0;
		uint32 rsz = mRom.mSize;

		if (mBoard.StartsWith("LOROM-RAM#A"))
		{
			bus.Map(romR, romW, "00-3f,80-bf:8000-ffff", rsz, 0, 0x8000);
			MapRam("70-7d,f0-ff:0000-ffff", 0x8000);
		}
		else if (mBoard.StartsWith("LOROM"))
		{
			bus.Map(romR, romW, "00-7d,80-ff:8000-ffff", rsz, 0, 0x8000);
			if (hasRam) MapRam("70-7d,f0-ff:0000-7fff", 0x8000);
		}
		else if (mBoard.StartsWith("HIROM"))
		{
			bus.Map(romR, romW, "00-3f,80-bf:8000-ffff", rsz, 0, 0);
			bus.Map(new (a, d) => mRom.Read(a, d), new (a, d) => mRom.Write(a, d), "40-7d,c0-ff:0000-ffff", rsz, 0, 0);
			if (hasRam) MapRam("20-3f,a0-bf:6000-7fff", 0xe000);
		}
		else if (mBoard.StartsWith("EXLOROM"))
		{
			bus.Map(romR, romW, "00-7d:8000-ffff", rsz, 0x400000, 0x808000);
			bus.Map(new (a, d) => mRom.Read(a, d), new (a, d) => mRom.Write(a, d), "80-ff:8000-ffff", rsz, 0x000000, 0x808000);
			if (hasRam) MapRam("70-7d,f0-ff:0000-7fff", 0x8000);
		}
		else if (mBoard.StartsWith("EXHIROM"))
		{
			bus.Map(romR, romW, "00-3f:8000-ffff", rsz, 0x400000, 0);
			bus.Map(new (a, d) => mRom.Read(a, d), new (a, d) => mRom.Write(a, d), "40-7d:0000-ffff", rsz, 0x400000, 0);
			bus.Map(new (a, d) => mRom.Read(a, d), new (a, d) => mRom.Write(a, d), "80-bf:8000-ffff", rsz, 0, 0xc00000);
			bus.Map(new (a, d) => mRom.Read(a, d), new (a, d) => mRom.Write(a, d), "c0-ff:0000-ffff", rsz, 0, 0xc00000);
			if (hasRam) MapRam("20-3f,a0-bf:6000-7fff", 0xe000);
		}
	}

	public void Power(bool reset) { }
}
