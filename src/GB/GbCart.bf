// Ported from ares (ISC license), ares/gb/cartridge/* and the cartridge analysis of mia/medium/game-boy.cpp
// Copyright (c) 2004-2025 ares team, Near et al. See ../../LICENSE-ares.txt
using System;
using System.IO;
using System.Collections;

namespace BeefEmu.GB;

enum GbMapper
{
	Linear,
	MBC1,
	MBC1M,
	MBC2,
	MBC3,
	MBC30,
	MBC5,
	MBC6,
	MBC7,
	MMM01,
	TAMA,
	HuC1,
	HuC3
}

// What mia's analyze() derives from the header
class GbCartInfo
{
	public GbMapper mapper = .Linear;
	public String mapperName = new .() ~ delete _;
	public String label = new .() ~ delete _;
	public String serial = new .() ~ delete _;
	public bool ram, battery, eeprom, flash, rtc, accelerometer, rumble;
	public uint32 ramSize, eepromSize, flashSize;
	public bool cgb; // header 0x143 bit 7
	public uint32 headerAddress;
}

static class GbTime
{
	// seconds since 1970-01-01 (UTC)
	public static int64 UnixNow()
	{
		return (DateTime.UtcNow.Ticks - 621355968000000000L) / 10000000L;
	}
}

abstract class GbBoard
{
	public GbCart mCart;
	public GbMemory mRom = new .() ~ delete _;
	public GbMemory mRam = new .() ~ delete _;

	public this(GbCart cart) { mCart = cart; }

	public virtual void Power() {}

	// thread entry: the default board just advances its clock by one second (cartridge.frequency() clocks)
	public virtual void Main() { Step(mCart.mTh.frequency); }

	public void Step(uint64 clocks)
	{
		mCart.mTh.clock += mCart.mTh.scalar * clocks;
	}

	public virtual uint8 Read(uint32 address, uint8 data) { return data; }
	public virtual void Write(uint32 address, uint8 data) {}

	// battery backed data outside of mRam (MBC7 EEPROM), and RTC data of boards that have one
	public virtual uint8[] ExtraSave => null;
	public virtual int RtcSize => 0;
	public virtual void LoadRtc(uint8[] rtc) {}
	public virtual void SaveRtc(uint8[] rtc) {}

	protected uint8 RamRead(uint32 address) => mRam.Read(address);
}

class GbBoardNone : GbBoard
{
	public this(GbCart cart) : base(cart) {}
	public override uint8 Read(uint32 address, uint8 data) { return 0xff; }
}

class GbBoardLinear : GbBoard
{
	public this(GbCart cart) : base(cart) {}

	public override uint8 Read(uint32 address, uint8 data)
	{
		if (address <= 0x7fff) return mRom.Read(address & 0x7fff);
		if (address >= 0xa000 && address <= 0xbfff)
		{
			if (!mRam.IsAllocated) return data;
			return mRam.Read(address & 0x1fff);
		}
		return data;
	}

	public override void Write(uint32 address, uint8 data)
	{
		if (address >= 0xa000 && address <= 0xbfff)
		{
			if (!mRam.IsAllocated) return;
			mRam.Write(address, data);
		}
	}
}

class GbBoardMBC1 : GbBoard
{
	bool mMode;
	uint32 mRomBank = 0x01;
	bool mRamEnable;
	uint32 mRamBank;

	public this(GbCart cart) : base(cart) {}

	public override void Power() { mMode = false; mRomBank = 1; mRamEnable = false; mRamBank = 0; }

	public override uint8 Read(uint32 address, uint8 data)
	{
		if (address <= 0x3fff)
		{
			if (mMode) return mRom.Read(mRamBank << 19 | (address & 0x3fff));
			return mRom.Read(address & 0x3fff);
		}

		if (address >= 0x4000 && address <= 0x7fff)
			return mRom.Read(mRamBank << 19 | mRomBank << 14 | (address & 0x3fff));

		if (address >= 0xa000 && address <= 0xbfff)
		{
			if (!mRam.IsAllocated || !mRamEnable) return 0xff;
			if (mMode) return mRam.Read(mRamBank << 13 | (address & 0x1fff));
			return mRam.Read(address & 0x1fff);
		}

		return data;
	}

	public override void Write(uint32 address, uint8 data)
	{
		if (address <= 0x1fff) { mRamEnable = (data & 15) == 0x0a; return; }
		if (address >= 0x2000 && address <= 0x3fff)
		{
			mRomBank = (uint32)(data & 0x1f);
			if (mRomBank == 0) mRomBank = 0x01;
			return;
		}
		if (address >= 0x4000 && address <= 0x5fff) { mRamBank = (uint32)(data & 3); return; }
		if (address >= 0x6000 && address <= 0x7fff) { mMode = (data & 1) != 0; return; }
		if (address >= 0xa000 && address <= 0xbfff)
		{
			if (!mRam.IsAllocated || !mRamEnable) return;
			if (mMode) { mRam.Write(mRamBank << 13 | (address & 0x1fff), data); return; }
			mRam.Write(address & 0x1fff, data);
		}
	}
}

// MBC1 with mapper bits repurposed for supporting multi-game cartridges
class GbBoardMBC1M : GbBoard
{
	bool mMode;
	uint32 mRomBank = 0x01; // n6

	public this(GbCart cart) : base(cart) {}

	public override void Power() { mMode = false; mRomBank = 1; }

	public override uint8 Read(uint32 address, uint8 data)
	{
		if (address <= 0x3fff)
		{
			if (!mMode) return mRom.Read(address & 0x3fff);
			return mRom.Read(((mRomBank >> 4) & 3) << 18 | (address & 0x3fff));
		}

		if (address >= 0x4000 && address <= 0x7fff)
			return mRom.Read(mRomBank << 14 | (address & 0x3fff));

		if (address >= 0xa000 && address <= 0xbfff)
		{
			if (!mRam.IsAllocated) return data;
			return mRam.Read(address & 0x1fff);
		}

		return data;
	}

	public override void Write(uint32 address, uint8 data)
	{
		if (address >= 0x2000 && address <= 0x3fff) mRomBank = (mRomBank & 0x30) | (uint32)(data & 15);
		if (address >= 0x4000 && address <= 0x5fff) mRomBank = (mRomBank & 0x0f) | (uint32)((data & 3) << 4);
		if (address >= 0x6000 && address <= 0x7fff) mMode = (data & 1) != 0;
		if (address >= 0xa000 && address <= 0xbfff)
		{
			if (!mRam.IsAllocated) return;
			mRam.Write(address & 0x3fff, data);
		}
	}
}

class GbBoardMBC2 : GbBoard
{
	uint32 mRomBank = 0x01;
	bool mRamEnable;

	public this(GbCart cart) : base(cart) {}

	public override void Power() { mRomBank = 1; mRamEnable = false; }

	public override uint8 Read(uint32 address, uint8 data)
	{
		if (address <= 0x3fff) return mRom.Read(address & 0x3fff);
		if (address >= 0x4000 && address <= 0x7fff) return mRom.Read(mRomBank << 14 | (address & 0x3fff));
		if (address >= 0xa000 && address <= 0xbfff)
		{
			if (!mRam.IsAllocated || !mRamEnable) return 0xff;
			int pair = mRam.Read((address >> 1) & 0xff);
			if ((address & 1) == 0) return (uint8)(0xf0 | (pair & 15));
			return (uint8)(0xf0 | (pair >> 4));
		}
		return data;
	}

	public override void Write(uint32 address, uint8 data)
	{
		if (address <= 0x3fff)
		{
			if ((address & 0x100) == 0) mRamEnable = (data & 15) == 0x0a;
			else
			{
				mRomBank = (uint32)(data & 15);
				if (mRomBank == 0) mRomBank = 1;
			}
			return;
		}

		if (address >= 0xa000 && address <= 0xbfff)
		{
			if (!mRam.IsAllocated || !mRamEnable) return;
			int idx = (int)((address >> 1) & 0xff);
			int pair = mRam.Read((uint32)idx);
			if ((address & 1) == 0) pair = (pair & 0xf0) | (data & 15);
			else pair = (pair & 0x0f) | ((data & 15) << 4);
			mRam.Write((uint32)idx, (uint8)pair);
		}
	}
}

class GbBoardMBC3 : GbBoard
{
	public bool mMBC30;
	uint32 mRomBank = 0x01;
	bool mRamEnable;
	uint32 mRamBank; // n4 in ares, but the full byte selects (>= 0x0d returns 0xff)

	// RTC
	int rSecond, rMinute, rHour, rDay;
	bool rHalt, rDayCarry;
	bool rLatch;
	int lSecond, lMinute, lHour, lDay;
	bool lHalt, lDayCarry;

	public this(GbCart cart) : base(cart) {}

	public override int RtcSize => mCart.mInfo.rtc ? 13 : 0;

	public override void LoadRtc(uint8[] rtc)
	{
		rSecond = rtc[0] & 63;
		rMinute = rtc[1] & 63;
		rHour = rtc[2] & 31;
		rDay = rtc[3] | (((int)rtc[4] & 1) << 8);
		rHalt = (rtc[4] & 0x40) != 0;
		rDayCarry = (rtc[4] & 0x80) != 0;

		uint64 timestamp = 0;
		for (int index < 8) timestamp |= (uint64)rtc[5 + index] << (index * 8);
		if (timestamp == 0 || timestamp == uint64.MaxValue)
		{
			DateTime t = DateTime.Now;
			rSecond = t.Second;
			rMinute = t.Minute;
			rHour = t.Hour;
			rDay = (int)((GbTime.UnixNow() / 86400) % 512);
			rHalt = false;
			rDayCarry = false;
			return;
		}
		int64 now = GbTime.UnixNow();
		int64 saved = (int64)timestamp;
		if (now <= saved) return;
		int64 diff = now - saved;
		while (diff >= 24 * 60 * 60) { TickDay(); diff -= 24 * 60 * 60; }
		while (diff >= 60 * 60) { TickHour(); diff -= 60 * 60; }
		while (diff >= 60) { TickMinute(); diff -= 60; }
		while (diff > 0) { TickSecond(); diff -= 1; }
	}

	public override void SaveRtc(uint8[] rtc)
	{
		rtc[0] = (uint8)rSecond;
		rtc[1] = (uint8)rMinute;
		rtc[2] = (uint8)rHour;
		rtc[3] = (uint8)(rDay & 0xff);
		rtc[4] = (uint8)(((rDay >> 8) & 1) | (rHalt ? 0x40 : 0) | (rDayCarry ? 0x80 : 0));
		int64 timestamp = GbTime.UnixNow();
		for (int index < 8) rtc[5 + index] = (uint8)(timestamp >> (index * 8));
	}

	// ares: step(frequency); if(!halt) tickSecond();  (the tick happens after the thread was resumed)
	bool mStarted;
	public override void Main()
	{
		if (mStarted) { if (!rHalt) TickSecond(); }
		mStarted = true;
		Step(mCart.mTh.frequency);
	}

	void TickSecond() { if (++rSecond == 60) { rSecond = 0; TickMinute(); } else rSecond &= 63; }
	void TickMinute() { if (++rMinute == 60) { rMinute = 0; TickHour(); } else rMinute &= 63; }
	void TickHour() { if (++rHour == 24) { rHour = 0; TickDay(); } else rHour &= 31; }
	void TickDay()
	{
		rDay = (rDay + 1) & 511;
		if (rDay == 0) rDayCarry = true;
	}

	public override uint8 Read(uint32 address, uint8 data)
	{
		if (address <= 0x3fff) return mRom.Read(address & 0x3fff);
		if (address >= 0x4000 && address <= 0x7fff) return mRom.Read(mRomBank << 14 | (address & 0x3fff));

		if (address >= 0xa000 && address <= 0xbfff)
		{
			// RAM disable affects RTC registers as well
			if (!mRamEnable) return 0xff;
			if (mRamBank <= (!mMBC30 ? 0x03U : 0x07U))
			{
				if (!mRam.IsAllocated) return 0xff;
				return mRam.Read(mRamBank << 13 | (address & 0x1fff));
			}
			if (mRamBank == 0x08) return (uint8)lSecond;
			if (mRamBank == 0x09) return (uint8)lMinute;
			if (mRamBank == 0x0a) return (uint8)lHour;
			if (mRamBank == 0x0b) return (uint8)(lDay & 0xff);
			if (mRamBank == 0x0c) return (uint8)(((lDay >> 8) & 1) | (lHalt ? 0x40 : 0) | (lDayCarry ? 0x80 : 0));
			return 0xff;
		}

		return data;
	}

	public override void Write(uint32 address, uint8 data)
	{
		if (address <= 0x1fff) { mRamEnable = (data & 15) == 0x0a; return; }

		if (address >= 0x2000 && address <= 0x3fff)
		{
			if (!mMBC30) mRomBank = (uint32)(data & 0x7f);
			else mRomBank = data;
			if (mRomBank == 0) mRomBank = 0x01;
			return;
		}

		if (address >= 0x4000 && address <= 0x5fff) { mRamBank = data; return; }

		if (address >= 0x6000 && address <= 0x7fff)
		{
			if (!rLatch && data == 1)
			{
				lSecond = rSecond;
				lMinute = rMinute;
				lHour = rHour;
				lDay = rDay;
				lHalt = rHalt;
				lDayCarry = rDayCarry;
			}
			rLatch = (data & 1) != 0;
			return;
		}

		if ((address & 0xe000) == 0xa000) // $a000-bfff
		{
			// RAM disable affects RTC registers as well
			if (!mRamEnable) return;
			if (mRamBank <= (!mMBC30 ? 0x03U : 0x07U))
			{
				if (!mRam.IsAllocated) return;
				mRam.Write(mRamBank << 13 | (address & 0x1fff), data);
			}
			else if (mRamBank == 0x08) rSecond = data & 63;
			else if (mRamBank == 0x09) rMinute = data & 63;
			else if (mRamBank == 0x0a) rHour = data & 31;
			else if (mRamBank == 0x0b) rDay = (rDay & 0x100) | data;
			else if (mRamBank == 0x0c)
			{
				rDay = (rDay & 0xff) | (((int)data & 1) << 8);
				rHalt = (data & 0x40) != 0;
				rDayCarry = (data & 0x80) != 0;
			}
			return;
		}
	}

	public override void Power()
	{
		mRomBank = 1;
		mRamEnable = false;
		mRamBank = 0;
		// rtc registers are initialized by load()
	}
}

class GbBoardMBC5 : GbBoard
{
	uint32 mRomBank = 0x01; // n9
	bool mRamEnable;
	uint32 mRamBank; // n4

	public this(GbCart cart) : base(cart) {}

	public override void Power() { mRomBank = 1; mRamEnable = false; mRamBank = 0; }

	public override uint8 Read(uint32 address, uint8 data)
	{
		if (address <= 0x3fff) return mRom.Read(address & 0x3fff);
		if (address >= 0x4000 && address <= 0x7fff) return mRom.Read(mRomBank << 14 | (address & 0x3fff));
		if (address >= 0xa000 && address <= 0xbfff)
		{
			if (!mRam.IsAllocated || !mRamEnable) return 0xff;
			return mRam.Read(mRamBank << 13 | (address & 0x1fff));
		}
		return data;
	}

	public override void Write(uint32 address, uint8 data)
	{
		if (address <= 0x1fff) { mRamEnable = (data & 15) == 0x0a; return; }
		if (address >= 0x2000 && address <= 0x2fff) { mRomBank = (mRomBank & 0x100) | data; return; }
		if (address >= 0x3000 && address <= 0x3fff) { mRomBank = (mRomBank & 0xff) | (uint32)(((int)data & 1) << 8); return; }
		if (address >= 0x4000 && address <= 0x5fff)
		{
			// todo (ares): add rumble timeout?
			mCart.mRumble = (data & 8) != 0;
			mRamBank = (uint32)(data & 15);
			return;
		}
		if (address >= 0xa000 && address <= 0xbfff)
		{
			if (!mRam.IsAllocated || !mRamEnable) return;
			mRam.Write(mRamBank << 13 | (address & 0x1fff), data);
		}
	}
}

class GbBoardMBC6 : GbBoard
{
	public GbMemory mFlash = new .() ~ delete _; // Macronix MX29F008TC-14 (writes unemulated)
	bool[2] mSelect; // 0 = ROM, 1 = Flash
	uint32[2] mBank; // n7
	bool mRamEnable;
	uint32[2] mRamBank; // n3
	bool mFlashEnable, mFlashWritable;

	public this(GbCart cart) : base(cart) {}

	public override void Power()
	{
		mSelect[0] = false; mSelect[1] = false; mBank[0] = 0; mBank[1] = 0;
		mRamEnable = false; mRamBank[0] = 0; mRamBank[1] = 0;
		mFlashEnable = false; mFlashWritable = false;
	}

	public override uint8 Read(uint32 address, uint8 data)
	{
		if (address <= 0x3fff) return mRom.Read(address & 0x3fff);

		if (address >= 0x4000 && address <= 0x5fff)
		{
			if (!mSelect[0]) return mRom.Read(mBank[0] << 13 | (address & 0x1fff));
			return mFlash.Read(mBank[0] << 13 | (address & 0x1fff));
		}

		if (address >= 0x6000 && address <= 0x7fff)
		{
			if (!mSelect[1]) return mRom.Read(mBank[1] << 13 | (address & 0x1fff));
			return mFlash.Read(mBank[1] << 13 | (address & 0x1fff));
		}

		if (address >= 0xa000 && address <= 0xafff)
		{
			if (!mRam.IsAllocated || !mRamEnable) return 0xff;
			return mRam.Read(mRamBank[0] << 12 | (address & 0xfff));
		}

		if (address >= 0xb000 && address <= 0xbfff)
		{
			if (!mRam.IsAllocated || !mRamEnable) return 0xff;
			return mRam.Read(mRamBank[1] << 12 | (address & 0xfff));
		}

		return data;
	}

	public override void Write(uint32 address, uint8 data)
	{
		if (address <= 0x03ff) { mRamEnable = (data & 15) == 0xa; return; }
		if (address >= 0x0400 && address <= 0x07ff) { mRamBank[0] = (uint32)(data & 7); return; }
		if (address >= 0x0800 && address <= 0x0bff) { mRamBank[1] = (uint32)(data & 7); return; }
		if (address >= 0x0c00 && address <= 0x0fff) { mFlashEnable = (data & 1) != 0; return; }
		if (address >= 0x1000 && address <= 0x1fff) { mFlashWritable = (data & 1) != 0; return; }
		if (address >= 0x2000 && address <= 0x27ff) { mBank[0] = (uint32)(data & 0x7f); return; }
		if (address >= 0x2800 && address <= 0x2fff) { mSelect[0] = (data & 8) != 0; return; }
		if (address >= 0x3000 && address <= 0x37ff) { mBank[1] = (uint32)(data & 0x7f); return; }
		if (address >= 0x3800 && address <= 0x3fff) { mSelect[1] = (data & 8) != 0; return; }

		if (address >= 0xa000 && address <= 0xafff)
		{
			if (!mRam.IsAllocated || !mRamEnable) return;
			mRam.Write(mRamBank[0] << 12 | (address & 0xfff), data);
			return;
		}

		if (address >= 0xb000 && address <= 0xbfff)
		{
			if (!mRam.IsAllocated || !mRamEnable) return;
			mRam.Write(mRamBank[1] << 12 | (address & 0xfff), data);
		}
	}
}

// Microchip 93LCx6 serial EEPROM (ares/component/eeprom/m93lcx6)
class GbEeprom93
{
	public uint8[] data = new uint8[2048] ~ delete _;
	public uint32 size;  // in bytes
	public uint32 width; // 8-bit (ORG=0) or 16-bit (ORG=1) configuration
	public bool endian;  // 16-bit mode: 0 = little-endian; 1 = big-endian

	public bool writable; // EWEN, EWDS
	public uint32 busy;   // busy cycles in milliseconds remaining for programming (write) operations to complete

	// input shift register
	uint32 inValue, inCount, inAddressLength, inDataLength;
	// output shift register
	public uint32 outValue, outCount;

	public bool Allocate(uint32 size, uint32 width, bool endian, uint8 fill)
	{
		if (size != 128 && size != 256 && size != 512 && size != 1024 && size != 2048) return false;
		if (width != 8 && width != 16) return false;

		this.size = size;
		this.width = width;
		this.endian = endian;

		for (int i < data.Count) data[i] = fill;

		inAddressLength = 0;
		inDataLength = width;

		// note: the 93LC56 and 93LC76 have an extra dummy address bit
		if (size == 128) inAddressLength = width == 16 ? 6 : 7; // 93LC46
		if (size == 256) inAddressLength = width == 16 ? 8 : 9; // 93LC56
		if (size == 512) inAddressLength = width == 16 ? 8 : 9; // 93LC66
		if (size == 1024) inAddressLength = width == 16 ? 10 : 11; // 93LC76
		if (size == 2048) inAddressLength = width == 16 ? 10 : 11; // 93LC86

		return true;
	}

	// 1ms frequency
	public void Clock()
	{
		// set during programming commands
		if (busy != 0) busy--;
	}

	public void Power()
	{
		busy = 0;
		InFlush();
		OutFlush();
	}

	void InFlush() { inValue = 0; inCount = 0; }
	void OutFlush() { outValue = 0; outCount = 0; }

	public bool InEdge => (inValue & 1) != 0;
	public bool OutEdge => (outValue & 1) != 0;

	bool OutRead()
	{
		bool bit = (outValue & 1) != 0;
		outValue >>= 1;
		outCount--;
		return bit;
	}

	void OutWrite(bool bit)
	{
		// wait for start bit
		if (!bit && outCount == 0) return;
		outValue = (outValue << 1) | (bit ? 1U : 0U);
		outCount++;
	}

	bool InRead()
	{
		bool bit = (inValue & 1) != 0;
		inValue >>= 1;
		inCount--;
		return bit;
	}

	public void InWrite(bool bit)
	{
		// wait for start bit
		if (!bit && inCount == 0) return;
		inValue = (inValue << 1) | (bit ? 1U : 0U);
		inCount++;
	}

	// the maybe<> accessors return -1 for "nothing"
	public int InStart() { if (inCount < 1) return -1; return (int)((inValue >> (inCount - 1)) & 1); }
	public int InOpcode() { if (inCount < 1 + 2) return -1; return (int)((inValue >> (inCount - 3)) & 3); }
	int InMode() { if (inCount < 1 + 2 + inAddressLength) return -1; return (int)((inValue >> (inCount - 5)) & 3); }
	int InAddress()
	{
		if (inCount < 1 + 2 + inAddressLength) return -1;
		return (int)((inValue >> (inCount - (3 + inAddressLength))) & ((1U << inAddressLength) - 1));
	}
	int InData()
	{
		if (inCount < 1 + 2 + inAddressLength + inDataLength) return -1;
		return (int)((inValue >> (inCount - (3 + inAddressLength + inDataLength))) & ((1U << inDataLength) - 1));
	}

	// increment the address portion of the input register for sequential reads
	public void InIncrement()
	{
		uint32 mask = (1U << inAddressLength) - 1;
		inValue = (inValue & ~mask) | ((inValue + 1) & mask);
	}

	public void Edge()
	{
		// wait for start
		if (InStart() < 0) return;
		int start = InStart();

		// start bit must be set
		if (start != 1) { InFlush(); return; }

		// wait for opcode
		if (InOpcode() < 0) return;
		int opcode = InOpcode();

		// wait for address
		if (InAddress() < 0) return;

		if (opcode == 0)
		{
			int mode = InMode();
			if (mode == 0) { WriteDisable(); return; }
			if (mode == 1) { WriteAll(); return; }
			if (mode == 2) { EraseAll(); return; }
			if (mode == 3) { WriteEnable(); return; }
		}
		if (opcode == 1) { Write(); return; }
		if (opcode == 2) { Read(); return; }
		if (opcode == 3) { Erase(); return; }
	}

	public void Read()
	{
		uint32 address = ((uint32)InAddress() << (width == 16 ? 1 : 0)) & (size - 1);
		OutFlush();
		for (uint32 index = 0; index < width; index++)
		{
			uint32 byteSel = ((index >> 3) & 1) ^ (!endian ? 1U : 0U);
			OutWrite(((data[address + byteSel] >> (index & 7)) & 1) != 0);
		}
		OutWrite(false); // reads have an extra dummy data bit
	}

	void Write()
	{
		if (InData() < 0) return; // wait for data
		if (!writable) { InFlush(); return; }
		uint32 address = ((uint32)InAddress() << (width == 16 ? 1 : 0)) & (size - 1);
		for (uint32 index = 0; index < width; index++)
		{
			uint32 byteSel = ((index >> 3) & 1) ^ (!endian ? 1U : 0U);
			uint8 mask = (uint8)(1 << (int)(index & 7));
			if (InRead()) data[address + byteSel] |= mask; else data[address + byteSel] &= (uint8)~mask;
		}
		busy = 4; // milliseconds
		InFlush();
	}

	void Erase()
	{
		if (!writable) { InFlush(); return; }
		uint32 address = ((uint32)InAddress() << (width == 16 ? 1 : 0)) & (size - 1);
		for (uint32 index = 0; index < width; index++)
		{
			uint32 byteSel = ((index >> 3) & 1) ^ (!endian ? 1U : 0U);
			data[address + byteSel] |= (uint8)(1 << (int)(index & 7));
		}
		busy = 4; // milliseconds
		InFlush();
	}

	void WriteAll()
	{
		if (InData() < 0) return; // wait for data
		if (!writable) { InFlush(); return; }
		uint32 word = (uint32)InData();
		if (width == 8) word |= word << 8;
		for (uint32 address = 0; address < size; address += 2)
		{
			for (uint32 index = 0; index < 16; index++)
			{
				uint32 byteSel = ((index >> 3) & 1) ^ (!endian ? 1U : 0U);
				uint8 mask = (uint8)(1 << (int)(index & 7));
				if (((word >> index) & 1) != 0) data[address + byteSel] |= mask; else data[address + byteSel] &= (uint8)~mask;
			}
		}
		busy = 16; // milliseconds
		InFlush();
	}

	void EraseAll()
	{
		if (!writable) { InFlush(); return; }
		for (int i < data.Count) data[i] = 0xff;
		busy = 8; // milliseconds
		InFlush();
	}

	void WriteEnable() { writable = true; InFlush(); }
	void WriteDisable() { writable = false; InFlush(); }

	// ---- MBC7 interface to the chip ----
	public bool select; // CS
	public bool clock;  // CLK

	public void EepromPower()
	{
		Power();
		select = false;
		clock = false;
	}

	public uint8 ReadIO()
	{
		int d = 0;
		if (!select)
		{
			d |= 1; // high-z when the chip is idle (not selected)
		}
		else if (busy != 0)
		{
			// low when a programming command is in progress
		}
		else if (outCount != 0)
		{
			if (OutEdge) d |= 1; // shift register data during read commands
		}
		else
		{
			d |= 1; // high-z during all other commands
		}
		if (InEdge) d |= 2;
		d |= 4 | 8 | 16 | 32;
		if (clock) d |= 0x40;
		if (select) d |= 0x80;
		return (uint8)d;
	}

	public void WriteIO(uint8 data)
	{
		// chip enters idle state on falling CS edge
		if (select && (data & 0x80) == 0) { EepromPower(); return; }

		// chip leaves idle state on rising CS edge
		select = (data & 0x80) != 0;
		if (!select) return;

		// input shift register clocks on rising edge
		bool newClock = (data & 0x40) != 0;
		bool raised = !clock && newClock;
		clock = newClock;
		if (!raised) return;

		// read mode
		if (outCount != 0 && (data & 2) == 0)
		{
			if (InStart() >= 0 && InStart() == 1)
			{
				if (InOpcode() >= 0 && InOpcode() == 2)
				{
					OutRead();
					if (outCount == 0)
					{
						// sequential read mode
						InIncrement();
						Read();
					}
				}
			}
			return;
		}
		OutFlush();

		InWrite((data & 2) != 0);
		Edge();
	}
}

class GbBoardMBC7 : GbBoard
{
	public const int Center = 0x81d0; // not 0x8000
	uint32 mRomBank = 0x01;
	bool[2] mRamEnable;
	int mAccX = Center, mAccY = Center;
	public GbEeprom93 mEeprom = new .() ~ delete _;

	public this(GbCart cart) : base(cart) {}

	public override uint8[] ExtraSave => mEeprom.data;

	public override void Power()
	{
		mEeprom.EepromPower();
		mRomBank = 1;
		mRamEnable[0] = false; mRamEnable[1] = false;
		mAccX = Center; mAccY = Center;
	}

	// ares: eeprom.main(); step(frequency / 1000)  -- about one millisecond
	public override void Main()
	{
		mEeprom.Clock(); // clocked at ~1000hz
		Step(mCart.mTh.frequency / 1000);
	}

	public override uint8 Read(uint32 address, uint8 data)
	{
		if (address <= 0x3fff) return mRom.Read(address & 0x3fff);
		if (address >= 0x4000 && address <= 0x7fff) return mRom.Read(mRomBank << 14 | (address & 0x3fff));

		if (address >= 0xa000 && address <= 0xafff)
		{
			if (!mRamEnable[0] || !mRamEnable[1]) return 0xff;

			switch ((address >> 4) & 15)
			{
			case 2: return (uint8)(mAccX & 0xff);
			case 3: return (uint8)(mAccX >> 8);
			case 4: return (uint8)(mAccY & 0xff);
			case 5: return (uint8)(mAccY >> 8);
			case 6: return 0x00; // z?
			case 7: return 0xff; // z?
			case 8: return mEeprom.ReadIO();
			default: {}
			}

			return 0xff;
		}

		return data;
	}

	public override void Write(uint32 address, uint8 data)
	{
		if (address <= 0x1fff)
		{
			mRamEnable[0] = (data & 15) == 0xa;
			if (!mRamEnable[0]) mRamEnable[1] = false;
			return;
		}

		if (address >= 0x2000 && address <= 0x3fff)
		{
			mRomBank = data;
			if (mRomBank == 0) mRomBank = 1;
			return;
		}

		if (address >= 0x4000 && address <= 0x5fff)
		{
			if (!mRamEnable[0]) return;
			mRamEnable[1] = data == 0x40;
		}

		if (address >= 0xa000 && address <= 0xafff)
		{
			if (!mRamEnable[0] || !mRamEnable[1]) return;

			switch ((address >> 4) & 15)
			{
			case 0:
				if (data != 0x55) break;
				mAccX = Center;
				mAccY = Center;
			case 1:
				if (data != 0xaa) break;
				// the host axis values are i16 (-32768..32767); ares: Center - (axis >> 8), clamped to 16 bits
				mAccX = Math.Max(0x0000, Math.Min(0xffff, Center - (mCart.mAxisX >> 8)));
				mAccY = Math.Max(0x0000, Math.Min(0xffff, Center - (mCart.mAxisY >> 8)));
			case 8:
				mEeprom.WriteIO(data);
			default: {}
			}

			return;
		}
	}
}

class GbBoardMMM01 : GbBoard
{
	bool mMode;
	uint32 mBase; // n6
	uint32 mBank = 0x01;
	bool mRamEnable;
	uint32 mRamBank;

	public this(GbCart cart) : base(cart) {}

	public override void Power() { mMode = false; mBase = 0; mBank = 1; mRamEnable = false; mRamBank = 0; }

	public override uint8 Read(uint32 address, uint8 data)
	{
		if (!mMode)
		{
			if (address <= 0x7fff) return mRom.Read(mRom.Size - 0x8000 + (address & 0x7fff));
			return data;
		}

		if (address <= 0x3fff) return mRom.Read((mBase << 14) + (address & 0x3fff));
		if (address >= 0x4000 && address <= 0x7fff) return mRom.Read((mBase << 14) + (mBank << 14) + (address & 0x3fff));
		if (address >= 0xa000 && address <= 0xbfff)
		{
			if (!mRam.IsAllocated || !mRamEnable) return 0xff;
			return mRam.Read(mRamBank << 13 | (address & 0x1fff));
		}
		return data;
	}

	public override void Write(uint32 address, uint8 data)
	{
		if (!mMode)
		{
			if (address <= 0x1fff) mMode = true;
			if (address >= 0x2000 && address <= 0x3fff) mBase = (uint32)(data & 0x3f);
			return;
		}

		if (address <= 0x1fff) mRamEnable = (data & 15) == 0x0a;
		if (address >= 0x2000 && address <= 0x3fff) mBank = data;
		if (address >= 0x4000 && address <= 0x5fff) mRamBank = data;
		if (address >= 0xa000 && address <= 0xbfff)
		{
			if (!mRam.IsAllocated || !mRamEnable) return;
			mRam.Write(mRamBank << 13 | (address & 0x1fff), data);
		}
	}
}

class GbBoardHuC1 : GbBoard
{
	bool mModel;
	uint32 mRomBank = 0x01;
	bool mRamWritable;
	uint32 mRamBank;

	public this(GbCart cart) : base(cart) {}

	public override void Power() { mModel = false; mRomBank = 1; mRamWritable = false; mRamBank = 0; }

	public override uint8 Read(uint32 address, uint8 data)
	{
		if (address <= 0x3fff) return mRom.Read(address & 0x3fff);
		if (address >= 0x4000 && address <= 0x7fff) return mRom.Read(mRomBank << 14 | (address & 0x3fff));
		if (address >= 0xa000 && address <= 0xbfff)
		{
			if (!mRam.IsAllocated) return 0xff;
			return mRam.Read(mRamBank << 13 | (address & 0x1fff));
		}
		return data;
	}

	public override void Write(uint32 address, uint8 data)
	{
		if (address <= 0x1fff) { mRamWritable = (data & 15) == 0x0a; return; }
		if (address >= 0x2000 && address <= 0x3fff)
		{
			mRomBank = data;
			if (mRomBank == 0) mRomBank = 0x01;
			return;
		}
		if (address >= 0x4000 && address <= 0x5fff) { mRamBank = data; return; }
		if (address >= 0x6000 && address <= 0x7fff) { mModel = (data & 1) != 0; return; }
		if (address >= 0xa000 && address <= 0xbfff)
		{
			if (!mRam.IsAllocated || !mRamWritable) return;
			mRam.Write(mRamBank << 13 | (address & 0x1fff), data);
		}
	}
}

class GbBoardHuC3 : GbBoard
{
	uint32 mRomBank = 0x01;
	bool mRamEnable;
	uint32 mRamBank;

	public this(GbCart cart) : base(cart) {}

	public override void Power() { mRomBank = 1; mRamEnable = false; mRamBank = 0; }

	public override uint8 Read(uint32 address, uint8 data)
	{
		if (address <= 0x3fff) return mRom.Read(address & 0x3fff);
		if (address >= 0x4000 && address <= 0x7fff) return mRom.Read(mRomBank << 14 | (address & 0x3fff));
		if (address >= 0xa000 && address <= 0xbfff)
		{
			if (!mRam.IsAllocated || !mRamEnable) return 0x01; // does not return open collection
			return mRam.Read(mRamBank << 13 | (address & 0x1fff));
		}
		return data;
	}

	public override void Write(uint32 address, uint8 data)
	{
		if (address <= 0x1fff) { mRamEnable = (data & 15) == 0x0a; return; }
		if (address >= 0x2000 && address <= 0x3fff) { mRomBank = data; return; }
		if (address >= 0x4000 && address <= 0x5fff) { mRamBank = data; return; }
		if (address >= 0xa000 && address <= 0xbfff)
		{
			if (!mRam.IsAllocated || !mRamEnable) return;
			mRam.Write(mRamBank << 13 | (address & 0x1fff), data);
		}
	}
}

// Tamagotchi 3 cartridge: TAMA5 + TMP47C243M MCU (high level emulation as in ares) + TC8521AM RTC
class GbBoardTAMA : GbBoard
{
	bool ioReady;
	uint32 ioSelect; // n4
	uint32 ioMode;   // n3
	uint32 ioIndex;  // n5
	uint32 ioInput;
	uint32 ioOutput;
	uint32 ioRomBank; // n5

	int year, month, day, hour, minute, second; // the RTC
	int meridian, leapYear, hourMode, test, rtcIndex;

	public this(GbCart cart) : base(cart) {}

	static int BcdDecode(int v) => (v >> 4) * 10 + (v & 15);
	static int BcdEncode(int v) => ((v / 10) << 4) | (v % 10);

	public override int RtcSize => 15;

	public override void LoadRtc(uint8[] rtc)
	{
		year = BcdDecode(rtc[0]);
		month = BcdDecode(rtc[1]);
		day = BcdDecode(rtc[2]);
		hour = BcdDecode(rtc[3]);
		minute = BcdDecode(rtc[4]);
		second = BcdDecode(rtc[5]);
		meridian = rtc[6] & 1;
		leapYear = (rtc[6] >> 1) & 3;
		hourMode = (rtc[6] >> 3) & 1;
		test = (rtc[6] >> 4) & 15;

		uint64 timestamp = 0;
		for (int index < 8) timestamp |= (uint64)rtc[7 + index] << (index * 8);
		if (timestamp == 0 || timestamp == uint64.MaxValue)
		{
			DateTime t = DateTime.Now;
			year = t.Year % 100;
			month = t.Month;
			day = t.Day;
			hour = t.Hour;
			minute = t.Minute;
			second = t.Second;
			meridian = t.Hour >= 12 ? 1 : 0;
			return;
		}
		int64 now = GbTime.UnixNow();
		int64 saved = (int64)timestamp;
		if (now <= saved) return;
		int64 diff = now - saved;
		while (diff >= 24 * 60 * 60) { TickDay(); diff -= 24 * 60 * 60; }
		while (diff >= 60 * 60) { TickHour(); diff -= 60 * 60; }
		while (diff >= 60) { TickMinute(); diff -= 60; }
		while (diff > 0) { TickSecond(); diff -= 1; }
	}

	public override void SaveRtc(uint8[] rtc)
	{
		rtc[0] = (uint8)BcdEncode(year);
		rtc[1] = (uint8)BcdEncode(month);
		rtc[2] = (uint8)BcdEncode(day);
		rtc[3] = (uint8)BcdEncode(hour);
		rtc[4] = (uint8)BcdEncode(minute);
		rtc[5] = (uint8)BcdEncode(second);
		rtc[6] = (uint8)(meridian | (leapYear << 1) | (hourMode << 3) | (test << 4));
		int64 timestamp = GbTime.UnixNow();
		for (int index < 8) rtc[7 + index] = (uint8)(timestamp >> (index * 8));
	}

	public override void Main()
	{
		TickSecond();
		Step(mCart.mTh.frequency);
	}

	public override uint8 Read(uint32 address, uint8 data)
	{
		if (address <= 0x3fff) return mRom.Read(address & 0x3fff);
		if (address >= 0x4000 && address <= 0x7fff) return mRom.Read(ioRomBank << 14 | (address & 0x3fff));

		if (address >= 0xa000 && address <= 0xbfff && (address & 1) == 0)
		{
			if (ioSelect == 0x0a) return (uint8)(0xf0 | (ioReady ? 1 : 0));

			if (ioMode == 0 || ioMode == 1)
			{
				if (ioSelect == 0x0c) return (uint8)(0xf0 | (ioOutput & 15));
				if (ioSelect == 0x0d) return (uint8)(0xf0 | ((ioOutput >> 4) & 15));
			}

			if (ioMode == 2 || ioMode == 4)
			{
				if (ioSelect == 0x0c || ioSelect == 0x0d)
				{
					int d = 0;
					if (rtcIndex == 0) d = minute % 10;
					if (rtcIndex == 1) d = minute / 10;
					if (rtcIndex == 2) d = hour % 10;
					if (rtcIndex == 3) d = hour / 10;
					if (rtcIndex == 4) d = day / 10;
					if (rtcIndex == 5) d = day % 10;
					if (rtcIndex == 6) d = month / 10;
					if (rtcIndex == 7) d = month % 10;
					rtcIndex = (rtcIndex + 1) & 255;
					return (uint8)(0xf0 | (d & 15));
				}
			}

			return 0xff;
		}

		if (address >= 0xa000 && address <= 0xbfff && (address & 1) == 1) return 0xff;

		return data;
	}

	public override void Write(uint32 address, uint8 data)
	{
		if (address >= 0xa000 && address <= 0xbfff && (address & 1) == 0)
		{
			if (ioSelect == 0x00) ioRomBank = (ioRomBank & 0x10) | (uint32)(data & 15);
			if (ioSelect == 0x01) ioRomBank = (ioRomBank & 0x0f) | (uint32)((data & 1) << 4);
			if (ioSelect == 0x04) ioInput = (ioInput & 0xf0) | (uint32)(data & 15);
			if (ioSelect == 0x05) ioInput = (ioInput & 0x0f) | (uint32)((data & 15) << 4);

			if (ioSelect == 0x06)
			{
				ioIndex = (ioIndex & 0x0f) | (uint32)((data & 1) << 4);
				ioMode = (uint32)((data >> 1) & 7);
			}

			if (ioSelect == 0x07)
			{
				ioIndex = (ioIndex & 0x10) | (uint32)(data & 15);

				if (ioMode == 0)
				{
					if (mRam.IsAllocated) mRam.Write(ioIndex, (uint8)ioInput);
				}

				if (ioMode == 1)
				{
					if (mRam.IsAllocated) ioOutput = mRam.Read(ioIndex);
				}

				if (ioMode == 2 && ioIndex == 0x04) minute = BcdDecode((int)ioInput);

				if (ioMode == 2 && ioIndex == 0x05)
				{
					hour = BcdDecode((int)ioInput);
					meridian = hour >= 12 ? 1 : 0;
				}

				if (ioMode == 4 && ioIndex == 0x00 && (ioInput & 15) == 0x7)
				{
					int d = BcdEncode(day);
					d = (d & 0xf0) | (int)((ioInput >> 4) & 15);
					day = BcdDecode(d);
				}

				if (ioMode == 4 && ioIndex == 0x00 && (ioInput & 15) == 0x8)
				{
					int d = BcdEncode(day);
					d = (d & 0x0f) | (int)(((ioInput >> 4) & 15) << 4);
					day = BcdDecode(d);
				}

				if (ioMode == 4 && ioIndex == 0x00 && (ioInput & 15) == 0x9)
				{
					int m = BcdEncode(month);
					m = (m & 0xf0) | (int)((ioInput >> 4) & 15);
					month = BcdDecode(m);
				}

				if (ioMode == 4 && ioIndex == 0x00 && (ioInput & 15) == 0xa)
				{
					int m = BcdEncode(month);
					m = (m & 0x0f) | (int)(((ioInput >> 4) & 15) << 4);
					month = BcdDecode(m);
				}

				if (ioMode == 4 && ioIndex == 0x00 && (ioInput & 15) == 0xb)
				{
					int y = BcdEncode(year);
					y = (y & 0xf0) | (int)((ioInput >> 4) & 15);
					year = BcdDecode(y);
				}

				if (ioMode == 4 && ioIndex == 0x00 && (ioInput & 15) == 0xc)
				{
					int y = BcdEncode(year);
					y = (y & 0x0f) | (int)(((ioInput >> 4) & 15) << 4);
					year = BcdDecode(y);
				}

				if (ioMode == 4 && ioIndex == 0x02 && (ioInput & 15) == 0xa)
				{
					hourMode = (int)((ioInput >> 4) & 1);
					second = 0; // hack: unclear where this is really being set (if it is at all)
				}

				if (ioMode == 4 && ioIndex == 0x02 && (ioInput & 15) == 0xb)
				{
					leapYear = (data >> 4) & 3;
				}

				if (ioMode == 4 && ioIndex == 0x02 && (ioInput & 15) == 0xe)
				{
					test = (int)((ioInput >> 4) & 15);
				}

				if (ioMode == 2 && ioIndex == 0x06) rtcIndex = 0;
			}

			return;
		}

		if (address >= 0xa000 && address <= 0xbfff && (address & 1) == 1)
		{
			ioSelect = (uint32)(data & 15);
			if (ioSelect == 0x0a) ioReady = true;
			return;
		}
	}

	public override void Power()
	{
		ioReady = false;
		ioSelect = 0;
		ioMode = 0;
		ioIndex = 0;
		ioInput = 0;
		ioOutput = 0;
		ioRomBank = 0;
		// rtc registers are initialized by load()
	}

	void TickSecond()
	{
		if (++second >= 60) { second = 0; TickMinute(); }
	}

	void TickMinute()
	{
		if (++minute >= 60) { minute = 0; TickHour(); } // ares calls tickDay here (looks like a typo)
	}

	void TickHour()
	{
		if (hourMode == 0 && ++hour >= 12)
		{
			hour = 0;
			meridian = (meridian + 1) & 1;
		}

		if (hourMode == 1 && ++hour >= 24)
		{
			hour = 0;
			meridian = hour >= 12 ? 1 : 0;
		}

		if ((hourMode == 0 && hour == 0 && meridian == 0) || (hourMode == 1 && hour == 0))
		{
			TickDay();
		}
	}

	void TickDay()
	{
		int[12] days = .(31, 28, 31, 30, 31, 30, 30, 31, 30, 31, 30, 31);
		if (leapYear == 0) days[1] = 29; // extra day in February for leap years

		if (++day > days[((month - 1) % 12 + 12) % 12])
		{
			day = 1;
			TickMonth();
		}
	}

	void TickMonth()
	{
		if (++month > 12)
		{
			month = 1;
			leapYear = (leapYear + 1) & 3;
			TickYear();
		}
	}

	void TickYear()
	{
		if (++year >= 100) year = 0;
	}
}

// The cartridge slot: header analysis (mia), board selection, save files and the RTC thread
class GbCart
{
	public Gb mGb;
	public GbCpu mCpu;
	public GbThread mTh;
	public GbCartInfo mInfo = new .() ~ delete _;
	public GbBoard mBoard ~ delete _;
	public bool mBootromEnable; // always false: this port starts from the post-boot state
	public bool mRumble;        // MBC5/MBC7 rumble line (not output anywhere)
	public int mAxisX, mAxisY;  // MBC7 accelerometer host values, i16 range
	public bool mValid;

	public this(Gb gb) { mGb = gb; }

	static uint8 RomAt(Span<uint8> rom, uint32 off) => off < (uint32)rom.Length ? rom[off] : 0xff;

	// Port of GameBoy::analyze() of mia/medium/game-boy.cpp
	public bool Analyze(Span<uint8> rom, String error)
	{
		if (rom.Length < 0x4000)
		{
			error.AppendF("ROM too small ({} bytes); minimum is 16384", rom.Length);
			return false;
		}
		var info = mInfo;

		uint32 size = (uint32)rom.Length;
		uint32 headerAddress = size < 0x8000 ? size : size - 0x8000;
		bool mmm01 = RomAt(rom, headerAddress + 0x0104) == 0xce && RomAt(rom, headerAddress + 0x0105) == 0xed
			&& RomAt(rom, headerAddress + 0x0106) == 0x66 && RomAt(rom, headerAddress + 0x0107) == 0x66
			&& RomAt(rom, headerAddress + 0x0108) == 0xcc && RomAt(rom, headerAddress + 0x0109) == 0x0d
			&& RomAt(rom, headerAddress + 0x0147) >= 0x0b && RomAt(rom, headerAddress + 0x0147) <= 0x0d;
		// MMM01 stores header at bottom of rom[]; all other mappers store header at top of rom[]
		if (!mmm01) headerAddress = 0;
		info.headerAddress = headerAddress;

		uint8 Read(uint32 offset) => RomAt(rom, headerAddress + offset);

		bool black = (Read(0x0143) & 0xc0) == 0x80; // cartridge works in DMG+CGB mode
		bool clear = (Read(0x0143) & 0xc0) == 0xc0; // cartridge works in CGB mode only
		info.cgb = black || clear;

		bool ram = false, battery = false, eeprom = false, flash = false, rtc = false, accelerometer = false, rumble = false;
		GbMapper mapper = .Linear;
		String mapperName = scope .();

		switch (Read(0x0147))
		{
		case 0x00: // no mapper
		case 0x01: mapper = .MBC1; mapperName.Set("MBC1");
		case 0x02: mapper = .MBC1; mapperName.Set("MBC1"); ram = true;
		case 0x03: mapper = .MBC1; mapperName.Set("MBC1"); battery = true; ram = true;
		case 0x05: mapper = .MBC2; mapperName.Set("MBC2"); ram = true;
		case 0x06: mapper = .MBC2; mapperName.Set("MBC2"); battery = true; ram = true;
		case 0x08: mapperName.Set("MBC0"); ram = true;
		case 0x09: mapperName.Set("MBC0"); battery = true; ram = true;
		case 0x0b: mapper = .MMM01; mapperName.Set("MMM01");
		case 0x0c: mapper = .MMM01; mapperName.Set("MMM01"); ram = true;
		case 0x0d: mapper = .MMM01; mapperName.Set("MMM01"); battery = true; ram = true;
		case 0x0f: mapper = .MBC3; mapperName.Set("MBC3"); battery = true; rtc = true;
		case 0x10: mapper = .MBC3; mapperName.Set("MBC3"); battery = true; ram = true; rtc = true;
		case 0x11: mapper = .MBC3; mapperName.Set("MBC3");
		case 0x12: mapper = .MBC3; mapperName.Set("MBC3"); ram = true;
		case 0x13: mapper = .MBC3; mapperName.Set("MBC3"); battery = true; ram = true;
		case 0x19: mapper = .MBC5; mapperName.Set("MBC5");
		case 0x1a: mapper = .MBC5; mapperName.Set("MBC5"); ram = true;
		case 0x1b: mapper = .MBC5; mapperName.Set("MBC5"); battery = true; ram = true;
		case 0x1c: mapper = .MBC5; mapperName.Set("MBC5"); rumble = true;
		case 0x1d: mapper = .MBC5; mapperName.Set("MBC5"); ram = true; rumble = true;
		case 0x1e: mapper = .MBC5; mapperName.Set("MBC5"); battery = true; ram = true; rumble = true;
		case 0x20: mapper = .MBC6; mapperName.Set("MBC6"); flash = true; battery = true; ram = true;
		case 0x22: mapper = .MBC7; mapperName.Set("MBC7"); battery = true; eeprom = true; accelerometer = true; rumble = true;
		case 0xfc: mapperName.Set("CAMERA"); // not supported: runs as a plain ROM
		case 0xfd: mapper = .TAMA; mapperName.Set("TAMA"); battery = true; ram = true; rtc = true;
		case 0xfe: mapper = .HuC3; mapperName.Set("HuC3");
		case 0xff: mapper = .HuC1; mapperName.Set("HuC1"); battery = true; ram = true;
		default: {}
		}

		// Game Boy: label = $0134-0143
		// Game Boy Color (early games): label = $0134-0142; model = $0143
		// Game Boy Color (later games): label = $0134-013e; serial = $013f-0142; model = $0143
		String label = scope .();
		int n = black || clear ? 15 : 16;
		for (int i < n)
		{
			uint8 b = Read((uint32)(0x0134 + i));
			if (b < 0x20 || b > 0x7e) b = (uint8)' ';
			label.Append((char8)b);
		}
		String serial = scope .();
		if (black || clear)
		{
			serial.Append(label.Substring(label.Length - 4));
			for (int ci < serial.Length)
				if (serial[ci] < (char8)65 || serial[ci] > (char8)90) { serial.Clear(); break; }
		}
		if (serial.Length > 0 && label.EndsWith(serial)) label.RemoveFromEnd(serial.Length);
		label.Trim();
		info.label.Set(label);
		info.serial.Set(serial);

		uint32 romSize = 0;
		switch (Read(0x0148))
		{
		case 0x00: romSize = 2 * 16 * 1024;
		case 0x01: romSize = 4 * 16 * 1024;
		case 0x02: romSize = 8 * 16 * 1024;
		case 0x03: romSize = 16 * 16 * 1024;
		case 0x04: romSize = 32 * 16 * 1024;
		case 0x05: romSize = 64 * 16 * 1024;
		case 0x06: romSize = 128 * 16 * 1024;
		case 0x07: romSize = 256 * 16 * 1024;
		case 0x52: romSize = 72 * 16 * 1024;
		case 0x53: romSize = 80 * 16 * 1024;
		case 0x54: romSize = 96 * 16 * 1024;
		default: romSize = 2 * 16 * 1024;
		}

		uint32 ramSize = 0;
		switch (Read(0x0149))
		{
		case 0x01: ramSize = 2 * 1024;
		case 0x02: ramSize = 8 * 1024;
		case 0x03: ramSize = 32 * 1024;
		case 0x04: ramSize = 128 * 1024;
		case 0x05: ramSize = 64 * 1024;
		default: ramSize = 0;
		}

		// ares recognizes the MBC1 multicarts by SHA-256 of the ROM (five known dumps). This port has no hash:
		// an MBC1 cartridge of exactly 1 MiB with a valid Nintendo logo at the start of bank $10 is taken as MBC1M.
		if (mapper == .MBC1 && size == 1024 * 1024 && RomAt(rom, 0x40104) == 0xce && RomAt(rom, 0x40105) == 0xed
			&& RomAt(rom, 0x40106) == 0x66 && RomAt(rom, 0x40107) == 0x66)
		{
			mapper = .MBC1M;
			mapperName.Set("MBC1#M");
		}

		if (mapper == .MBC2 && ram) ramSize = 256;
		if (mapper == .MBC3 && (romSize > 2 * 1024 * 1024 || ramSize > 32 * 1024)) { mapper = .MBC30; mapperName.Set("MBC30"); }
		if (mapper == .MBC6 && ram) ramSize = 32 * 1024;
		if (mapper == .TAMA && ram) ramSize = 32;
		uint32 flashSize = 0;
		if (mapper == .MBC6 && flash) flashSize = 1024 * 1024;
		// the mia analysis gives HuC3 no RAM at all (the board reads 0x01 there); with the header's size the
		// bank registers at least keep working for games that save
		if (mapper == .HuC3 && ramSize > 0) { ram = true; battery = true; }

		// Game Boy header does not specify EEPROM size: detect via game label instead
		//   Command Master:        EEPROM = 512 bytes
		//   Kirby Tilt 'n' Tumble: EEPROM = 256 bytes
		//   Korokoro Kirby:        EEPROM = 256 bytes
		uint32 eepromSize = 0;
		if (mapper == .MBC7 && eeprom)
		{
			eepromSize = 256; // fallback guess; supported values are 128, 256, 512, 1024, 2048
			if (label == "CMASTER" && serial == "KCEJ") eepromSize = 512;
			if (label == "KIRBY TNT" && serial == "KTNE") eepromSize = 256;
			if (label == "KORO2 KIRBY" && serial == "KKKJ") eepromSize = 256;
		}

		info.mapper = mapper;
		info.mapperName.Set(mapperName);
		info.ram = ram && ramSize != 0;
		info.ramSize = ramSize;
		info.battery = battery;
		info.eeprom = eeprom;
		info.eepromSize = eepromSize;
		info.flash = flash;
		info.flashSize = flashSize;
		info.rtc = rtc && (mapper == .MBC3 || mapper == .MBC30 || mapper == .TAMA);
		info.accelerometer = accelerometer;
		info.rumble = rumble;
		return true;
	}

	public bool LoadRom(Span<uint8> rom, String error)
	{
		if (!Analyze(rom, error)) return false;

		GbBoard board = null;
		switch (mInfo.mapper)
		{
		case .Linear: board = new GbBoardLinear(this);
		case .MBC1: board = new GbBoardMBC1(this);
		case .MBC1M: board = new GbBoardMBC1M(this);
		case .MBC2: board = new GbBoardMBC2(this);
		case .MBC3: board = new GbBoardMBC3(this);
		case .MBC30: { let b = new GbBoardMBC3(this); b.mMBC30 = true; board = b; }
		case .MBC5: board = new GbBoardMBC5(this);
		case .MBC6: board = new GbBoardMBC6(this);
		case .MBC7: board = new GbBoardMBC7(this);
		case .MMM01: board = new GbBoardMMM01(this);
		case .TAMA: board = new GbBoardTAMA(this);
		case .HuC1: board = new GbBoardHuC1(this);
		case .HuC3: board = new GbBoardHuC3(this);
		}
		delete mBoard;
		mBoard = board;

		board.mRom.Allocate((uint32)rom.Length);
		board.mRom.Load(rom);
		if (mInfo.ram) board.mRam.Allocate(mInfo.ramSize); // RAM starts out as 0xff like in mia
		if (mInfo.mapper == .MBC6 && mInfo.flashSize != 0)
			((GbBoardMBC6)board).mFlash.Allocate(mInfo.flashSize);
		if (mInfo.mapper == .MBC7 && mInfo.eeprom)
		{
			// always allocated, 16-bit organisation, blank = 0xff (mia only creates it with a save file)
			((GbBoardMBC7)board).mEeprom.Allocate(mInfo.eepromSize, 16, false, 0xff);
		}
		mValid = true;
		return true;
	}

	// battery files: RAM / EEPROM in <rom>.sav, RTC in <rom>.rtc
	public void LoadSave(StringView savePath)
	{
		if (mBoard == null || !File.Exists(savePath)) return;
		var data = scope List<uint8>();
		if (File.ReadAll(savePath, data) case .Err) return;

		if (mBoard.mRam.IsAllocated)
		{
			uint32 n = Math.Min((uint32)data.Count, mBoard.mRam.mSize);
			for (uint32 i = 0; i < n; i++) mBoard.mRam.mData[i] = data[(int)i];
		}
		let extra = mBoard.ExtraSave;
		if (extra != null && mInfo.eeprom)
		{
			int n = Math.Min(data.Count, (int)((GbBoardMBC7)mBoard).mEeprom.size);
			for (int i < n) extra[i] = data[i];
		}
	}

	public void LoadRtc(StringView rtcPath)
	{
		if (mBoard == null) return;
		int size = mBoard.RtcSize;
		if (size == 0) return;
		var buf = scope uint8[size];
		for (int i < size) buf[i] = 0xff;
		if (File.Exists(rtcPath))
		{
			var data = scope List<uint8>();
			if (File.ReadAll(rtcPath, data) case .Ok)
				for (int i < Math.Min(size, data.Count)) buf[i] = data[i];
		}
		mBoard.LoadRtc(buf);
	}

	public void SaveFiles(StringView savePath, StringView rtcPath)
	{
		if (mBoard == null) return;
		if (mInfo.battery)
		{
			if (mBoard.mRam.IsAllocated)
			{
				var data = scope List<uint8>();
				for (uint32 i < mBoard.mRam.mSize) data.Add(mBoard.mRam.mData[i]);
				File.WriteAll(savePath, data);
			}
			else if (mInfo.eeprom && mBoard.ExtraSave != null)
			{
				var data = scope List<uint8>();
				for (uint32 i < ((GbBoardMBC7)mBoard).mEeprom.size) data.Add(mBoard.ExtraSave[i]);
				File.WriteAll(savePath, data);
			}
		}
		int size = mBoard.RtcSize;
		if (size > 0 && mInfo.battery)
		{
			var buf = scope uint8[size];
			mBoard.SaveRtc(buf);
			File.WriteAll(rtcPath, Span<uint8>(buf));
		}
	}

	public void Power()
	{
		mTh.uniqueID = 0;
		mTh.SetFrequency(4 * 1024 * 1024);
		mTh.clock = 0;
		mBootromEnable = false;
		mRumble = false;
		if (mBoard == null) mBoard = new GbBoardNone(this);
		mBoard.Power();
	}

	public void RunThread()
	{
		let cpuTh = &mCpu.mTh;
		repeat
		{
			mBoard.Main();
		}
		while (!(cpuTh.clock < mTh.clock));
	}

	[Inline] public uint8 Read(uint32 address, uint8 data)
	{
		return mBoard.Read(address, data);
	}

	[Inline] public void Write(uint32 address, uint8 data)
	{
		mBoard.Write(address, data);
	}
}
