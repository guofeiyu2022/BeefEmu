// Ported from ares (ISC license), ares/fc/cartridge/board/{board,hvc-nrom,hvc-sxrom,hvc-txrom,
// hvc-uxrom,hvc-cnrom,hvc-axrom}.cpp and the iNES -> board table in mia/medium/famicom.cpp.
// Copyright (c) 2004-2025 ares team, Near et al. See ../../LICENSE-ares.txt
using System;
using System.IO;
using System.Collections;

namespace BeefEmu.FC;

abstract class Board
{
	public Famicom mSys;

	public ByteMem mProgramROM = new .() ~ delete _;
	public ByteMem mProgramRAM = new .() ~ delete _;
	public ByteMem mCharacterROM = new .() ~ delete _;
	public ByteMem mCharacterRAM = new .() ~ delete _;

	public bool mBattery;

	// Test-ROM convenience (--prgram): give boards 8 KB PRG-RAM when the header declares none.
	public static bool sForcePrgRam;

	// Number of CPU cycles the cartridge "thread" advances per Tick(). ares boards that do not
	// override main() idle for 4096 cycles at a time; boards that do (MMC1, MMC3 ...) run each cycle.
	protected uint32 mTickSpan = 4096;

	public virtual void Power() {}
	public virtual void Main() {}
	public virtual uint8 ReadPrg(uint32 address, uint8 data) => data;
	public virtual void WritePrg(uint32 address, uint8 data) {}
	public virtual uint8 ReadChr(uint32 address, uint8 data = 0) => data;
	public virtual void WriteChr(uint32 address, uint8 data) {}
	public virtual void PpuAddressBus(uint16 address) {}
	public virtual void Scanline(uint32 y) {}

	// Battery-backed PRG-RAM (ares: board->save()).
	public void LoadSave(StringView path)
	{
		if (!mBattery) return;
		var data = scope List<uint8>();
		if (File.ReadAll(path, data) case .Ok)
		{
			uint32 n = Math.Min((uint32)data.Count, mProgramRAM.Size);
			for (uint32 i = 0; i < n; i++) mProgramRAM.mData[i] = data[(int)i];
		}
	}

	public void SaveRam(StringView path)
	{
		if (!mBattery) return;
		File.WriteAll(path, Span<uint8>(mProgramRAM.mData, 0, (int)mProgramRAM.Size));
	}

	public void Tick()
	{
		Main();
		mSys.mClkCart += (uint64)mTickSpan * mSys.mCpuDivider;
	}

	// ---- iNES loader ------------------------------------------------------------------------

	public static Board CreateFromInes(Span<uint8> file, String error, out Region region)
	{
		region = .NTSCU;
		if (file.Length < 16 || file[0] != (uint8)'N' || file[1] != (uint8)'E' || file[2] != (uint8)'S' || file[3] != 0x1a)
		{
			error.Append("not an iNES file (missing NES\\x1a header)");
			return null;
		}

		uint32 mapper = ((uint32)(file[7] >> 4) << 4) | (uint32)(file[6] >> 4);
		uint32 mirror = (uint32)(((file[6] & 0x08) >> 2) | (file[6] & 0x01));
		uint32 prgrom = (uint32)file[4] * 0x4000;
		uint32 chrrom = (uint32)file[5] * 0x2000;
		uint32 prgram = 0;
		uint32 prgnvram = 0;
		uint32 chrram = chrrom == 0 ? 8192 : 0;
		uint32 chrnvram = 0;
		uint32 submapper = 0;
		bool battery = (file[6] & 0x02) != 0;
		bool trainer = (file[6] & 0x04) != 0;

		bool iNes2 = (file[7] & 0x0c) == 0x08;
		if (iNes2)
		{
			mapper |= (uint32)(file[8] & 0x0f) << 8;
			submapper = (uint32)(file[8] >> 4);

			prgrom = Nes2RomSize(file[4], (uint32)(file[9] & 0x0f), 0x4000);
			chrrom = Nes2RomSize(file[5], (uint32)(file[9] >> 4), 0x2000);

			uint32 prgramShift = (uint32)(file[10] & 0x0f);
			uint32 prgnvramShift = (uint32)(file[10] >> 4);
			uint32 chrramShift = (uint32)(file[11] & 0x0f);
			uint32 chrnvramShift = (uint32)(file[11] >> 4);
			prgram = prgramShift == 0 ? 0 : (64U << prgramShift);
			prgnvram = prgnvramShift == 0 ? 0 : (64U << prgnvramShift);
			chrram = chrramShift == 0 ? 0 : (64U << chrramShift);
			chrnvram = chrnvramShift == 0 ? 0 : (64U << chrnvramShift);

			uint32 timing = (uint32)(file[12] & 3);
			if (timing == 1) region = .PAL;
		}

		Board board = null;
		switch (mapper)
		{
		case 0:
			board = new NromBoard(mirror != 0);
		case 1:
			board = new SxRomBoard();
			if (!iNes2) prgram = 8192;
		case 2:
			board = new UxRomBoard(mirror != 0);
		case 3:
			board = new CnRomBoard(mirror != 0);
		case 4:
			if (submapper != 1 && submapper != 3) // 1 = MMC6, 3 = Acclaim MC-ACC: not ported yet
			{
				board = new TxRomBoard();
				if (!iNes2) prgram = 8192;
			}
		case 7:
			board = new AxRomBoard();
		}

		if (board == null)
		{
			error.AppendF("unsupported iNES mapper {} (submapper {})", mapper, submapper);
			return null;
		}

		// mia: non-EEPROM boards fold NVRAM into the plain RAM size
		prgram += prgnvram;
		if (sForcePrgRam && prgram == 0) prgram = 8192;
		chrram += chrnvram;

		uint32 offset = 16 + (trainer ? 512U : 0U);
		if (offset + prgrom + chrrom > (uint32)file.Length)
		{
			error.AppendF("truncated ROM: header wants {} bytes, file has {}", offset + prgrom + chrrom, file.Length);
			delete board;
			return null;
		}

		if (prgrom > 0)
		{
			board.mProgramROM.Allocate(prgrom);
			board.mProgramROM.Load(file.Slice((int)offset, (int)prgrom));
		}
		offset += prgrom;
		if (chrrom > 0)
		{
			board.mCharacterROM.Allocate(chrrom);
			board.mCharacterROM.Load(file.Slice((int)offset, (int)chrrom));
		}
		if (prgram > 0) board.mProgramRAM.Allocate(prgram);
		if (chrram > 0) board.mCharacterRAM.Allocate(chrram);
		board.mBattery = battery && prgram > 0;
		return board;
	}

	static uint32 Nes2RomSize(uint8 lsb, uint32 msb, uint32 multiplier)
	{
		if (msb == 0xf)
		{
			uint32 e = (uint32)(lsb >> 2);
			uint32 m = (uint32)((lsb & 3) * 2 + 1);
			return (1U << e) * m;
		}
		return ((msb << 8) | lsb) * multiplier;
	}

	// Nametable fetch for boards with fixed horizontal/vertical mirroring.
	protected uint32 FixedMirror(uint32 address, bool vertical)
	{
		return ((address >> (vertical ? 0 : 1)) & 0x0400) | (address & 0x03ff);
	}
}

// ---------------------------------------------------------------------------------------------
// HVC-NROM
class NromBoard : Board
{
	bool mMirror; // false = horizontal, true = vertical

	public this(bool vertical) { mMirror = vertical; }

	public override uint8 ReadPrg(uint32 address, uint8 data)
	{
		if (address < 0x6000) return data;
		if (address < 0x8000 && !mProgramRAM.IsPresent) return data;
		if (address < 0x8000) return mProgramRAM.Read(address);
		return mProgramROM.Read(address);
	}

	public override void WritePrg(uint32 address, uint8 data)
	{
		if (address < 0x6000) return;
		if (address < 0x8000 && !mProgramRAM.IsPresent) return;
		if (address < 0x8000) mProgramRAM.Write(address, data);
	}

	public override uint8 ReadChr(uint32 address, uint8 data)
	{
		if ((address & 0x2000) != 0)
			return mSys.mPpu.ReadCIRAM(FixedMirror(address, mMirror));
		if (mCharacterROM.IsPresent) return mCharacterROM.Read(address);
		if (mCharacterRAM.IsPresent) return mCharacterRAM.Read(address);
		return data;
	}

	public override void WriteChr(uint32 address, uint8 data)
	{
		if ((address & 0x2000) != 0)
		{
			mSys.mPpu.WriteCIRAM(FixedMirror(address, mMirror), data);
			return;
		}
		if (mCharacterRAM.IsPresent) mCharacterRAM.Write(address, data);
	}
}

// ---------------------------------------------------------------------------------------------
// HVC-SXROM (MMC1B2)
class SxRomBoard : Board
{
	uint8 mWriteDelay;
	uint8 mShiftCount;
	uint8 mShiftValue;   // n5
	uint8 mMirrorMode;   // n2
	uint8 mProgramMode;  // n1
	uint8 mProgramSize;  // n1
	uint8 mCharacterMode; // n1
	uint8[2] mCharacterBank; // n5
	uint8 mProgramBank;  // n4
	bool mRamDisable;

	public this() { mTickSpan = 1; }

	public override void Main()
	{
		if (mWriteDelay != 0) mWriteDelay--;
	}

	uint32 AddressProgramROM(uint32 address)
	{
		uint32 region = (address & 0x4000) != 0 ? 1 : 0;
		uint32 bank = ((uint32)mProgramBank & ~1U) | region; // n5
		if (mProgramSize == 1)
		{
			bank = region == 0 ? 0x0 : 0xf;
			if (region != mProgramMode) bank = mProgramBank;
		}
		// SXROM: CHR bank bit 4 selects the 256K outer bank
		bank = (bank & ~0x10U) | ((uint32)(mCharacterBank[0] & 0x10));
		return (bank << 14) | (address & 0x3fff);
	}

	uint32 AddressProgramRAM(uint32 address)
	{
		uint32 bank = ((uint32)mCharacterBank[0] >> 2) & 3;
		return (bank << 13) | (address & 0x1fff);
	}

	uint32 AddressCHR(uint32 address)
	{
		uint32 region = (address & 0x1000) != 0 ? 1 : 0;
		uint32 bank = mCharacterBank[region];
		if (mCharacterMode == 0) bank = ((uint32)mCharacterBank[0] & ~1U) | region;
		return (bank << 12) | (address & 0x0fff);
	}

	uint32 AddressCIRAM(uint32 address)
	{
		switch (mMirrorMode)
		{
		case 0: return 0x0000 | (address & 0x03ff);
		case 1: return 0x0400 | (address & 0x03ff);
		case 2: return (address & 0x0400) | (address & 0x03ff);
		default: return ((address >> 1) & 0x0400) | (address & 0x03ff);
		}
	}

	public override uint8 ReadPrg(uint32 address, uint8 data)
	{
		if ((address & 0xe000) == 0x6000)
		{
			if (!mProgramRAM.IsPresent || mRamDisable) return 0x00;
			return mProgramRAM.Read(AddressProgramRAM(address));
		}

		if ((address & 0x8000) != 0)
			return mProgramROM.Read(AddressProgramROM(address));

		return data;
	}

	public override void WritePrg(uint32 address, uint8 data)
	{
		if ((address & 0xe000) == 0x6000)
		{
			if (!mProgramRAM.IsPresent || mRamDisable) return;
			mProgramRAM.Write(AddressProgramRAM(address), data);
			return;
		}

		if ((address & 0x8000) != 0) WriteIO(address, data);
	}

	void WriteIO(uint32 address, uint8 data)
	{
		if (mWriteDelay != 0) return;
		mWriteDelay = 2;

		if ((data & 0x80) != 0)
		{
			mShiftCount = 0;
			mProgramSize = 1;
			mProgramMode = 1;
		}
		else
		{
			mShiftValue = (uint8)(((data & 1) << 4) | (mShiftValue >> 1));
			mShiftCount++;
			if (mShiftCount == 5)
			{
				mShiftCount = 0;
				switch ((address >> 13) & 3)
				{
				case 0:
					mMirrorMode = (uint8)(mShiftValue & 3);
					mProgramMode = (uint8)((mShiftValue >> 2) & 1);
					mProgramSize = (uint8)((mShiftValue >> 3) & 1);
					mCharacterMode = (uint8)((mShiftValue >> 4) & 1);
				case 1:
					mCharacterBank[0] = (uint8)(mShiftValue & 0x1f);
				case 2:
					mCharacterBank[1] = (uint8)(mShiftValue & 0x1f);
				case 3:
					mProgramBank = (uint8)(mShiftValue & 0x0f);
					mRamDisable = ((mShiftValue >> 4) & 1) != 0; // MMC1B2 > MMC1A
				}
			}
		}
	}

	public override uint8 ReadChr(uint32 address, uint8 data)
	{
		if ((address & 0x2000) != 0) return mSys.mPpu.ReadCIRAM(AddressCIRAM(address));
		if (mCharacterROM.IsPresent) return mCharacterROM.Read(AddressCHR(address));
		if (mCharacterRAM.IsPresent) return mCharacterRAM.Read(AddressCHR(address));
		return data;
	}

	public override void WriteChr(uint32 address, uint8 data)
	{
		if ((address & 0x2000) != 0) { mSys.mPpu.WriteCIRAM(AddressCIRAM(address), data); return; }
		if (mCharacterRAM.IsPresent) mCharacterRAM.Write(AddressCHR(address), data);
	}

	public override void Power()
	{
		mProgramMode = 1;
		mProgramSize = 1;
		mCharacterBank[1] = 1;
	}
}

// ---------------------------------------------------------------------------------------------
// HVC-TLROM (MMC3B)
class TxRomBoard : Board
{
	uint8 mCharacterMode; // n1
	uint8 mProgramMode;   // n1
	uint8 mBankSelect;    // n3
	uint8[2] mProgramBank;   // n6
	uint8[6] mCharacterBank; // n8
	bool mMirror;
	bool mRamEnable;
	bool mRamWritable;
	uint8 mIrqLatch;
	uint8 mIrqCounter;
	bool mIrqEnable;
	uint8 mIrqDelay;
	bool mIrqLine;
	uint16 mCharacterAddress;

	public this() { mTickSpan = 1; }

	public override void Main()
	{
		if (mIrqDelay != 0) mIrqDelay--;
		mSys.mCpu.IrqLine(mIrqLine);
	}

	public override uint8 ReadPrg(uint32 address, uint8 data)
	{
		if (address < 0x6000) return data;

		if (address < 0x8000)
		{
			if (!mRamEnable || !mProgramRAM.IsPresent) return data;
			return mProgramRAM.Read(address & 0x1fff);
		}

		uint32 bank = 0;
		switch ((address >> 13) & 3)
		{
		case 0: bank = mProgramMode == 0 ? mProgramBank[0] : 0x3eU;
		case 1: bank = mProgramBank[1];
		case 2: bank = mProgramMode == 1 ? mProgramBank[0] : 0x3eU;
		case 3: bank = 0x3f;
		}

		return mProgramROM.Read((bank << 13) | (address & 0x1fff));
	}

	public override void WritePrg(uint32 address, uint8 data)
	{
		if (address < 0x6000) return;

		if (address < 0x8000)
		{
			if (!mRamEnable || !mRamWritable) return;
			if (!mProgramRAM.IsPresent) return;
			mProgramRAM.Write(address & 0x1fff, data);
			return;
		}

		switch (address & 0xe001)
		{
		case 0x8000:
			mBankSelect = (uint8)(data & 7);
			mProgramMode = (uint8)((data >> 6) & 1);
			mCharacterMode = (uint8)((data >> 7) & 1);
		case 0x8001:
			switch (mBankSelect)
			{
			case 0: mCharacterBank[0] = (uint8)(data & ~1);
			case 1: mCharacterBank[1] = (uint8)(data & ~1);
			case 2: mCharacterBank[2] = data;
			case 3: mCharacterBank[3] = data;
			case 4: mCharacterBank[4] = data;
			case 5: mCharacterBank[5] = data;
			case 6: mProgramBank[0] = (uint8)(data & 0x3f);
			case 7: mProgramBank[1] = (uint8)(data & 0x3f);
			}
		case 0xa000:
			mMirror = (data & 1) != 0;
		case 0xa001:
			mRamWritable = (data & 0x40) == 0;
			mRamEnable = (data & 0x80) != 0;
		case 0xc000:
			mIrqLatch = data;
		case 0xc001:
			mIrqCounter = 0;
		case 0xe000:
			mIrqEnable = false;
			mIrqLine = false;
		case 0xe001:
			mIrqEnable = true;
		}
	}

	uint32 AddressCHR(uint32 address)
	{
		if (mCharacterMode == 0)
		{
			if (address <= 0x07ff) return ((uint32)mCharacterBank[0] << 10) | (address & 0x7ff);
			if (address <= 0x0fff) return ((uint32)mCharacterBank[1] << 10) | (address & 0x7ff);
			if (address <= 0x13ff) return ((uint32)mCharacterBank[2] << 10) | (address & 0x3ff);
			if (address <= 0x17ff) return ((uint32)mCharacterBank[3] << 10) | (address & 0x3ff);
			if (address <= 0x1bff) return ((uint32)mCharacterBank[4] << 10) | (address & 0x3ff);
			return ((uint32)mCharacterBank[5] << 10) | (address & 0x3ff);
		}
		else
		{
			if (address <= 0x03ff) return ((uint32)mCharacterBank[2] << 10) | (address & 0x3ff);
			if (address <= 0x07ff) return ((uint32)mCharacterBank[3] << 10) | (address & 0x3ff);
			if (address <= 0x0bff) return ((uint32)mCharacterBank[4] << 10) | (address & 0x3ff);
			if (address <= 0x0fff) return ((uint32)mCharacterBank[5] << 10) | (address & 0x3ff);
			if (address <= 0x17ff) return ((uint32)mCharacterBank[0] << 10) | (address & 0x7ff);
			return ((uint32)mCharacterBank[1] << 10) | (address & 0x7ff);
		}
	}

	uint32 AddressCIRAM(uint32 address)
	{
		return ((address >> (mMirror ? 1 : 0)) & 0x0400) | (address & 0x03ff);
	}

	public override uint8 ReadChr(uint32 address, uint8 data)
	{
		if ((address & 0x2000) != 0) return mSys.mPpu.ReadCIRAM(AddressCIRAM(address));
		if (mCharacterRAM.IsPresent) return mCharacterRAM.Read(AddressCHR(address));
		return mCharacterROM.Read(AddressCHR(address));
	}

	public override void WriteChr(uint32 address, uint8 data)
	{
		if ((address & 0x2000) != 0) { mSys.mPpu.WriteCIRAM(AddressCIRAM(address), data); return; }
		if (mCharacterRAM.IsPresent) mCharacterRAM.Write(AddressCHR(address), data);
	}

	public override void Power()
	{
		mRamEnable = true;
		mRamWritable = true;
	}

	// The MMC3 clocks its scanline counter on rising edges of PPU A12, filtered by irqDelay.
	public override void PpuAddressBus(uint16 address)
	{
		if ((mCharacterAddress & 0x1000) == 0 && (address & 0x1000) != 0)
		{
			bool clocking = mIrqDelay == 0;
			mIrqDelay = 6;

			if (clocking)
			{
				if (mIrqCounter == 0)
					mIrqCounter = (uint8)(mIrqLatch + 1);

				mIrqCounter--;
				if (mIrqCounter == 0)
				{
					if (mIrqEnable) mIrqLine = true;
				}
			}
		}
		mCharacterAddress = address;
	}
}

// ---------------------------------------------------------------------------------------------
// HVC-UOROM
class UxRomBoard : Board
{
	bool mMirror;
	uint8 mProgramBank;

	public this(bool vertical) { mMirror = vertical; }

	public override uint8 ReadPrg(uint32 address, uint8 data)
	{
		if (address < 0x6000) return data;
		if (address < 0x8000 && !mProgramRAM.IsPresent) return data;
		if (address < 0x8000) return mProgramRAM.Read(address);
		uint32 bank = ((address >> 14) & 1) == 0 ? mProgramBank : 0xffU;
		return mProgramROM.Read((bank << 14) | (address & 0x3fff));
	}

	public override void WritePrg(uint32 address, uint8 data)
	{
		if (address < 0x6000) return;
		if (address < 0x8000 && !mProgramRAM.IsPresent) return;
		if (address < 0x8000) { mProgramRAM.Write(address, data); return; }
		mProgramBank = data;
	}

	public override uint8 ReadChr(uint32 address, uint8 data)
	{
		if ((address & 0x2000) != 0) return mSys.mPpu.ReadCIRAM(FixedMirror(address, mMirror));
		if (mCharacterROM.IsPresent) return mCharacterROM.Read(address);
		if (mCharacterRAM.IsPresent) return mCharacterRAM.Read(address);
		return data;
	}

	public override void WriteChr(uint32 address, uint8 data)
	{
		if ((address & 0x2000) != 0) { mSys.mPpu.WriteCIRAM(FixedMirror(address, mMirror), data); return; }
		if (mCharacterRAM.IsPresent) mCharacterRAM.Write(address, data);
	}
}

// ---------------------------------------------------------------------------------------------
// HVC-CNROM
class CnRomBoard : Board
{
	bool mMirror;
	uint8 mCharacterBank; // n2

	public this(bool vertical) { mMirror = vertical; }

	public override uint8 ReadPrg(uint32 address, uint8 data)
	{
		if (address < 0x6000) return data;
		if (address < 0x8000 && !mProgramRAM.IsPresent) return data;
		if (address < 0x8000) return mProgramRAM.Read(address);
		return mProgramROM.Read(address & 0x7fff);
	}

	public override void WritePrg(uint32 address, uint8 data)
	{
		if (address < 0x6000) return;
		if (address < 0x8000 && !mProgramRAM.IsPresent) return;
		if (address < 0x8000) { mProgramRAM.Write(address, data); return; }
		// bus conflict: the ROM output ANDs with the written value
		mCharacterBank = (uint8)(data & mProgramROM.Read(address & 0x7fff) & 3);
	}

	public override uint8 ReadChr(uint32 address, uint8 data)
	{
		if ((address & 0x2000) != 0) return mSys.mPpu.ReadCIRAM(FixedMirror(address, mMirror));
		return mCharacterROM.Read(((uint32)mCharacterBank << 13) | (address & 0x1fff));
	}

	public override void WriteChr(uint32 address, uint8 data)
	{
		if ((address & 0x2000) != 0) mSys.mPpu.WriteCIRAM(FixedMirror(address, mMirror), data);
	}
}

// ---------------------------------------------------------------------------------------------
// HVC-AOROM
class AxRomBoard : Board
{
	uint8 mProgramBank = 0x0f; // n4
	bool mMirror;

	public override uint8 ReadPrg(uint32 address, uint8 data)
	{
		if (address < 0x8000) return data;
		return mProgramROM.Read(((uint32)mProgramBank << 15) | (address & 0x7fff));
	}

	public override void WritePrg(uint32 address, uint8 data)
	{
		if (address < 0x8000) return;
		mProgramBank = (uint8)(data & 0x0f);
		mMirror = (data & 0x10) != 0;
	}

	public override uint8 ReadChr(uint32 address, uint8 data)
	{
		if ((address & 0x2000) != 0)
			return mSys.mPpu.ReadCIRAM(((mMirror ? 1U : 0U) << 10) | (address & 0x3ff));
		if (mCharacterROM.IsPresent) return mCharacterROM.Read(address);
		if (mCharacterRAM.IsPresent) return mCharacterRAM.Read(address);
		return data;
	}

	public override void WriteChr(uint32 address, uint8 data)
	{
		if ((address & 0x2000) != 0)
		{
			mSys.mPpu.WriteCIRAM(((mMirror ? 1U : 0U) << 10) | (address & 0x3ff), data);
			return;
		}
		if (mCharacterRAM.IsPresent) mCharacterRAM.Write(address, data);
	}

	public override void Power()
	{
		mProgramBank = 0x0f;
	}
}
