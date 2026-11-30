// Ported from ares (ISC license), ares/gba/cartridge/*, ares/component/rtc/s3511a/* and the ROM analysis in
// mia/medium/game-boy-advance.cpp
// Copyright (c) 2004-2025 ares team, Near et al. See ../../LICENSE-ares.txt
using System;
using System.IO;
using System.Collections;

namespace BeefEmu.GBA;

// Seiko S-3511A real-time clock plus the 32768 Hz thread that drives it (ares: Cartridge::RTC)
class Rtc : IThreadMain
{
	Gba mGba;
	public Thread mThread;

	// bytes 0-6: date/time data, BCD; byte 7: status register; bytes 8-15: last timestamp; bytes 16-17: alarm register
	public const int Size = 18;
	public uint8[18] data;

	bool cs, sio, sck;
	uint8 inBuffer, outBuffer;
	uint32 shift;   // n3
	uint32 index;   // n3
	bool rwSelect;
	uint32 regSelect; // n3
	bool cmdLatched;
	uint32 counter;   // n15
	bool irq;

	public this(Gba gba)
	{
		mGba = gba;
		mThread = new Thread(gba.mSched, this);
	}

	public ~this() { delete mThread; }

	ref uint8 year => ref data[0];
	ref uint8 month => ref data[1];
	ref uint8 day => ref data[2];
	ref uint8 weekday => ref data[3];
	ref uint8 hour => ref data[4];
	ref uint8 minute => ref data[5];
	ref uint8 second => ref data[6];
	ref uint8 status => ref data[7];
	ref uint8 alarmHour => ref data[16];
	ref uint8 alarmMinute => ref data[17];

	static uint8 Bcd(int n) => (uint8)(((n / 10) << 4) | (n % 10));

	// calculate time between last play of game and current time; increment RTC by said amount of seconds
	public void Load()
	{
		uint64 timestamp = 0;
		for (int n < 8) timestamp |= (uint64)data[8 + n] << (8 * n);

		if (timestamp == 0 || timestamp + 1 == 0)
		{
			// new save file
			let now = DateTime.Now;
			year = Bcd(now.Year % 100);
			month = Bcd(now.Month);
			day = Bcd(now.Day);
			weekday = (uint8)(int)now.DayOfWeek;
			hour = Bcd(now.Hour);
			minute = Bcd(now.Minute);
			second = Bcd(now.Second);
			status = 0x82;
			alarmHour = 0x00;
			alarmMinute = 0x80;
			return;
		}

		if ((status & 0x15) != 0)
		{
			// these status bits are always 0; reset state on invalid status.
			InitRegs(false);
			return;
		}

		uint64 nowSec = UnixNow();
		if (nowSec > timestamp)
		{
			uint64 elapsed = nowSec - timestamp;
			while (elapsed-- != 0) TickSecond();
		}
	}

	static uint64 UnixNow() => (uint64)((DateTime.UtcNow - DateTime(1970, 1, 1)).TotalSeconds);

	// save time when game is unloaded
	public void Save()
	{
		uint64 timestamp = UnixNow();
		for (int n < 8) data[8 + n] = (uint8)(timestamp >> (8 * n));
	}

	public void Power()
	{
		cs = false; sio = false; sck = false;
		inBuffer = 0; outBuffer = 0; shift = 0; index = 0;
		rwSelect = false; regSelect = 0; cmdLatched = false; counter = 0;
		mThread.Create(32768);
	}

	// IThreadMain
	public void Main()
	{
		counter = (counter + 1) & 0x7fff;
		if (counter == 0) TickSecond();
		CheckAlarm();
		mThread.Step(1);
		mThread.Synchronize(mGba.mCpu.mThread);
	}

	void IrqLevel(bool value)
	{
		// trigger IRQ on rising edge
		bool irqPrev = irq;
		irq = value;
		if (!irqPrev && irq) mGba.mCpu.SetInterruptFlag(GbaCpu.InterruptBits.Cartridge);
	}

	static uint8 BcdIncrement(ref uint8 d)
	{
		if ((d & 0x0f) >= 0x09)
			d = (uint8)((d & 0xf0) + 0x10);
		else
			d++;
		return d;
	}

	void TickSecond()
	{
		if (BcdIncrement(ref second) < 0x60) return;
		second = 0;
		if (BcdIncrement(ref minute) < 0x60) return;
		minute = 0;

		if ((status & 0x40) != 0)
		{
			// 24-hour clock
			if ((BcdIncrement(ref hour) & 0x7f) < 0x24) return;
			hour &= ~0x3f;
		}
		else
		{
			// 12-hour clock
			if ((BcdIncrement(ref hour) & 0x7f) < 0x12) return;
			hour &= ~0x3f;
			hour ^= 0x80;
		}

		weekday += 1;
		weekday %= 7;

		uint32[12] bcdDaysInMonth = .(0x31, 0x28, 0x31, 0x30, 0x31, 0x30, 0x31, 0x31, 0x30, 0x31, 0x30, 0x31);
		if (year != 0 && (year & 3) == 0) bcdDaysInMonth[1]++;
		if (BcdIncrement(ref day) <= bcdDaysInMonth[month % 12]) return;
		day = 1;
		if (BcdIncrement(ref month) <= 0x12) return;
		month = 1;
		BcdIncrement(ref year);
	}

	void CheckAlarm()
	{
		// todo (ares): a lot of this is vaguely informed guesswork.
		if ((status & 0x08) != 0)
		{
			// per-minute edge/steady
			if (counter < 256) IrqLevel(true);
			if ((status & 0x02) != 0 && second == 0x30 && counter == 0) IrqLevel(false);
		}
		else if ((status & 0x02) != 0)
		{
			// selected frequency steady
			uint32 duty = ((counter << 1) ^ 0xffff) & 0xffff;
			uint32 mask = alarmHour | ((uint32)alarmMinute << 8);
			IrqLevel((duty & mask) != 0);
		}
		else if ((status & 0x20) != 0)
		{
			// alarm
			if ((status & 0x40) != 0)
				IrqLevel((hour & 0x3f) == (alarmHour & 0x3f) && (minute & 0x7f) == (alarmMinute & 0x7f)); // 24-hour clock
			else
				IrqLevel((hour & 0xbf) == (alarmHour & 0xbf) && (minute & 0x7f) == (alarmMinute & 0x7f)); // 12-hour clock
		}
		else
		{
			IrqLevel(false);
		}
	}

	public bool ReadSIO() => sio | !rwSelect | !cs;

	public void WriteCS(bool d)
	{
		bool csPrev = cs;
		cs = d;

		// clear command status on falling edge
		if (csPrev && !cs)
		{
			inBuffer = 0x00;
			shift = 0;
			index = 0;
			rwSelect = false;
			cmdLatched = false;
		}
	}

	public void WriteSIO(bool d) { sio = d; }

	public void WriteSCK(bool d)
	{
		bool sckPrev = sck | !cs;
		sck = d;

		// only read SIO data if CS is raised
		if (!cs) return;

		// process command and output data on falling edge of SCK
		if (sckPrev && !sck)
		{
			if (!cmdLatched && shift == 0) WriteCommand();
			if (cmdLatched && rwSelect && shift == 0) ReadRegister();
			sio = ((outBuffer >> (int)shift) & 1) != 0;
		}

		// sample RTC command data on rising edge of SCK
		if (!sckPrev && sck)
		{
			// add bit into input buffer
			inBuffer = (uint8)((inBuffer & ~(1 << (int)shift)) | ((sio ? 1 : 0) << (int)shift));
			shift = (shift + 1) & 7;
			if (cmdLatched && !rwSelect && shift == 0) WriteRegister();
		}
	}

	void WriteCommand()
	{
		uint32 magic = (uint32)inBuffer >> 4;
		uint32 cmd = (uint32)inBuffer & 15;

		if (magic != 0b0110)
		{
			// flip bit order of command
			magic = cmd;
			cmd = (uint32)(((inBuffer >> 7) & 1) | (((inBuffer >> 6) & 1) << 1) | (((inBuffer >> 5) & 1) << 2) | (((inBuffer >> 4) & 1) << 3));
		}

		if (magic != 0b0110) return; // invalid command

		rwSelect = (cmd & 1) != 0;
		regSelect = (cmd >> 1) & 7;
		cmdLatched = true;

		// process any registers that have an effect on write without a payload
		if (rwSelect) return;
		switch (regSelect)
		{
		case 0:
			// RESET
			InitRegs(true);
		default:
		}
	}

	void ReadRegister()
	{
		switch (regSelect)
		{
		case 1:
			// STATUS
			outBuffer = status;
		case 2:
			// DATETIME
			switch (index)
			{
			case 0: outBuffer = year; index = (index + 1) & 7;
			case 1: outBuffer = month; index = (index + 1) & 7;
			case 2: outBuffer = day; index = (index + 1) & 7;
			case 3: outBuffer = weekday; index = (index + 1) & 7;
			case 4: outBuffer = hour; index = (index + 1) & 7;
			case 5: outBuffer = minute; index = (index + 1) & 7;
			default: outBuffer = second;
			}
		case 3:
			// TIME
			switch (index)
			{
			case 0: outBuffer = hour; index = (index + 1) & 7;
			case 1: outBuffer = minute; index = (index + 1) & 7;
			default: outBuffer = second;
			}
		case 4:
			// ALARM
			switch (index)
			{
			case 0: outBuffer = alarmHour; index = (index + 1) & 7;
			default: outBuffer = alarmMinute;
			}
			// (ares falls through to the default below; the result is overwritten there)
			outBuffer = 0xff;
		default:
			outBuffer = 0xff;
		}
	}

	void WriteRegister()
	{
		switch (regSelect)
		{
		case 1:
			// STATUS
			status = (uint8)((status & ~0x02) | (inBuffer & 0x02));
			status = (uint8)((status & ~0x08) | (inBuffer & 0x08));
			status = (uint8)((status & ~0x20) | (inBuffer & 0x20));
			status = (uint8)((status & ~0x40) | (inBuffer & 0x40));
			status = (uint8)((status & ~0x80) | (status & inBuffer & 0x80));
		case 2:
			// DATETIME
			switch (index)
			{
			case 0: year = inBuffer; index = (index + 1) & 7;
			case 1: month = inBuffer; index = (index + 1) & 7;
			case 2: day = inBuffer; index = (index + 1) & 7;
			case 3: weekday = inBuffer; index = (index + 1) & 7;
			case 4: hour = inBuffer; index = (index + 1) & 7;
			case 5: minute = inBuffer; index = (index + 1) & 7;
			default: second = (uint8)((second & 0x80) | (inBuffer & 0x7f));
			}
		case 3:
			// TIME
			switch (index)
			{
			case 0: hour = inBuffer; index = (index + 1) & 7;
			case 1: minute = inBuffer; index = (index + 1) & 7;
			default: second = (uint8)((second & 0x80) | (inBuffer & 0x7f));
			}
		case 4:
			// ALARM
			switch (index)
			{
			case 0: alarmHour = inBuffer; index = (index + 1) & 7;
			default: alarmMinute = inBuffer;
			}
		default:
		}
	}

	void InitRegs(bool reset)
	{
		year = 0;
		month = 1;
		day = 1;
		weekday = 0;
		hour = 0;
		minute = 0;
		second = 0;
		status = reset ? 0x00 : 0x82;
		alarmHour = 0x00;
		alarmMinute = reset ? 0x00 : 0x80;
	}
}

class Cartridge
{
	Gba mGba;

	// ---- MROM ----
	uint16[] mMromData ~ delete _;
	uint32 mMromDataMask;
	public uint32 mMromSize;
	uint32 mMromPageAddr; // n16
	public bool mMromBurst;
	bool mMromMirror;

	// ---- SRAM / EEPROM / FLASH ----
	uint8[] mSram = new uint8[32 * 1024] ~ delete _;
	uint32 mSramSize;
	uint32 mSramMask;

	uint8[] mEeprom = new uint8[8 * 1024] ~ delete _;
	uint32 mEepromSize;
	uint32 mEepromMask;
	uint32 mEepromTest;
	uint32 mEepromBits;
	enum EepromMode { Wait, Command, ReadAddress, ReadValidate, ReadData, WriteAddress, WriteData, WriteValidate }
	EepromMode mEepromMode;
	uint32 mEepromOffset;
	uint32 mEepromAddress;
	uint32 mEepromAddressBits;

	uint8[] mFlash = new uint8[128 * 1024] ~ delete _;
	uint32 mFlashSize;
	uint32 mFlashId;
	bool mFlashUnlockHi, mFlashUnlockLo, mFlashIdMode, mFlashEraseMode, mFlashBankSelect, mFlashWriteSelect;
	uint32 mFlashBank;

	// ---- GPIO ----
	uint32 mGpioLatch;     // n4
	uint32 mGpioDirection; // n4
	bool mGpioReadEnable;

	public Rtc mRtc;
	public String mTitle = new .() ~ delete _;

	bool mHasSram, mHasEeprom, mHasFlash, mHasRtc;
	public bool mLoaded;

	public this(Gba gba)
	{
		mGba = gba;
		mRtc = new Rtc(gba);
		mSramSize = 32 * 1024;
		mEepromSize = 8 * 1024;
		mFlashSize = 128 * 1024;
	}

	public ~this() { delete mRtc; }

	public bool HasSaveData => mHasSram || mHasEeprom || mHasFlash;

	public void DescribeSave(String s)
	{
		s.AppendF("sram={} eeprom={} flash={} (id {:X}, {} KiB) rtc={} mirror={} romSize={}", mHasSram, mHasEeprom, mHasFlash, mFlashId, mFlashSize / 1024, mHasRtc, mMromMirror, mMromSize);
	}

	static bool Contains(Span<uint8> rom, StringView needle)
	{
		for (int n = 0; n + (int)needle.Length <= rom.Length - 16; n++)
		{
			bool match = true;
			for (int i < needle.Length)
				if (rom[n + i] != (uint8)needle[i]) { match = false; break; }
			if (match) return true;
		}
		return false;
	}

	// ares: Cartridge::connect() together with mia's GameBoyAdvance::analyze()
	public bool LoadRom(Span<uint8> rom, String error)
	{
		if (rom.Length < 0xc0)
		{
			error.Append("ROM is too small to be a GBA image");
			return false;
		}

		mLoaded = false;
		mHasSram = false; mHasEeprom = false; mHasFlash = false; mHasRtc = false;

		// game code and mirroring (a handful of Classic NES Series / Famicom Mini titles)
		String gameCode = scope .();
		for (int i < 4) gameCode.Append((char8)rom[0xac + i]);
		StringView[?] mirrorCodes = .(
			"FBME", "FADE", "FDKE", "FEBE", "FICE", "FSME", "FZLE", "FDME", "FMRE", "FP7E", "FXVE", "FLBE", "FADP",
			"FSRJ", "FGZJ", "FSMJ", "FDKJ", "FICJ", "FEBJ", "FZLJ", "FPMJ", "FXVJ", "FMPJ", "FBMJ", "FSOJ", "FMBJ",
			"FCLJ", "FBFJ", "FWCJ", "FDMJ", "FDDJ", "FTBJ", "FMKJ", "FTWJ", "FGGJ", "FM2J", "FADJ", "FSDJ");
		mMromMirror = false;
		for (let code in mirrorCodes)
			if (gameCode == code) mMromMirror = true;

		// save type detection: the first identifier found (in this order) wins, with a few per-game overrides
		List<String> saveTypes = scope .();
		if (gameCode == "A2YE") saveTypes.Add(scope:: String("NONE"));       // Top Gun - Combat Zones (USA)
		if (gameCode == "ALUE") saveTypes.Add(scope:: String("EEPROM_V"));   // Super Monkey Ball Jr. (USA)
		if (gameCode == "AR8E") saveTypes.Add(scope:: String("EEPROM_V"));   // Rocky (USA)
		if (gameCode == "AROP") saveTypes.Add(scope:: String("EEPROM_V"));   // Rocky (Europe)
		if (gameCode == "BR4J") saveTypes.Add(scope:: String("FLASH512_V")); // Rockman EXE 4.5 - Real Operation (Japan)

		StringView[?] identifiers = .("SRAM_V", "SRAM_F_V", "EEPROM_V", "FLASH_V", "FLASH512_V", "FLASH1M_V");
		for (let id in identifiers)
		{
			if (Contains(rom, id))
			{
				bool have = false;
				for (let s in saveTypes) if (s == id) have = true;
				if (!have) saveTypes.Add(scope:: String(id));
			}
		}
		bool hasRTC = Contains(rom, "SIIRTC_V");

		// ---- MROM ----
		mMromSize = Math.Min((uint32)(32 * 1024 * 1024), (uint32)rom.Length);
		uint32 elements = mMromSize >> 1;
		uint32 rounded = Mem.Round(elements);
		mMromDataMask = rounded - 1;
		delete mMromData;
		mMromData = new uint16[rounded];
		for (int i < mMromData.Count) mMromData[i] = 0xffff;
		for (uint32 i < elements) mMromData[i] = (uint16)(rom[(int)(i * 2)] | ((uint32)rom[(int)(i * 2 + 1)] << 8));
		for (uint32 a = elements; a <= mMromDataMask; a++)
			mMromData[a] = mMromData[Mem.Mirror(a, elements)];

		// ---- save memory ----
		for (int i < mSram.Count) mSram[i] = 0xff;
		for (int i < mEeprom.Count) mEeprom[i] = 0xff;
		for (int i < mFlash.Count) mFlash[i] = 0xff;

		StringView first = saveTypes.Count > 0 ? saveTypes[0] : "";
		if (first.StartsWith("SRAM_V") || first.StartsWith("SRAM_F_V"))
		{
			mHasSram = true;
			mSramSize = 32 * 1024;
			mSramMask = mSramSize - 1;
		}
		if (first.StartsWith("EEPROM_V"))
		{
			mHasEeprom = true;
			mEepromSize = 0;
			mEepromBits = 0;
			if (mEepromSize == 0) { mEepromSize = 8192; mEepromBits = 0; } // auto-detect size
			mEepromMask = (mMromSize > (uint32)(16 * 1024 * 1024)) ? 0x0fffff00U : 0x0f000000U;
			mEepromTest = (mMromSize > (uint32)(16 * 1024 * 1024)) ? 0x0dffff00U : 0x0d000000U;
		}
		if (first.StartsWith("FLASH_V") || first.StartsWith("FLASH512_V"))
		{
			mHasFlash = true;
			mFlashSize = 64 * 1024;
			mFlashId = 0x1cc2; // Macronix, 64 KiB
		}
		if (first.StartsWith("FLASH1M_V"))
		{
			mHasFlash = true;
			mFlashSize = 128 * 1024;
			mFlashId = 0x09c2; // Macronix, 128 KiB
		}
		if (hasRTC)
		{
			mHasRtc = true;
			for (int i < Rtc.Size) mRtc.data[i] = 0;
		}

		mLoaded = true;
		return true;
	}

	// battery files: a single .sav with the active backup type, and .rtc for the clock
	public void LoadSave(StringView path)
	{
		var data = scope List<uint8>();
		if (File.ReadAll(path, data) case .Ok)
		{
			if (mHasSram)
			{
				uint32 n = Math.Min((uint32)data.Count, mSramSize);
				for (uint32 i < n) mSram[i] = data[(int)i];
			}
			if (mHasEeprom)
			{
				if (data.Count > 0)
				{
					uint32 n = Math.Min((uint32)data.Count, 8192U);
					mEepromBits = n <= 512 ? 6 : 14;
					mEepromSize = n <= 512 ? 512U : 8192U;
					for (uint32 i < n) mEeprom[i] = data[(int)i];
				}
			}
			if (mHasFlash)
			{
				uint32 n = Math.Min((uint32)data.Count, mFlashSize);
				for (uint32 i < n) mFlash[i] = data[(int)i];
			}
		}
	}

	public void LoadRtc(StringView path)
	{
		if (!mHasRtc) return;
		var data = scope List<uint8>();
		if (File.ReadAll(path, data) case .Ok)
		{
			for (int i < Math.Min(data.Count, Rtc.Size)) mRtc.data[i] = data[i];
		}
		mRtc.Load();
	}

	public void SaveFiles(StringView savePath, StringView rtcPath)
	{
		if (mHasSram) File.WriteAll(savePath, Span<uint8>(mSram.CArray(), (int)mSramSize));
		if (mHasEeprom) File.WriteAll(savePath, Span<uint8>(mEeprom.CArray(), (int)mEepromSize));
		if (mHasFlash) File.WriteAll(savePath, Span<uint8>(mFlash.CArray(), (int)mFlashSize));
		if (mHasRtc)
		{
			mRtc.Save();
			File.WriteAll(rtcPath, Span<uint8>(&mRtc.data[0], Rtc.Size));
		}
	}

	public void Power()
	{
		EepromPower();
		FlashPower();
		if (mHasRtc) mRtc.Power();
	}

	// ---- cartridge.hpp ---------------------------------------------------------------------

	public void StartBurst(uint32 address)
	{
		mMromPageAddr = (address >> 1) & 0xffff;
		mMromBurst = true;
	}

	uint32 MromBurstAddr(uint32 address)
	{
		if ((address & 0x1fffe) == 0x1fffe) mMromBurst = false;
		uint32 page = (address >> 17) & 0xff;
		return (page << 17) | (mMromPageAddr << 1);
	}

	uint16 MromRead(uint32 address)
	{
		var address;
		if (address >= mMromSize)
		{
			if (!mMromMirror) return (uint16)mMromPageAddr;
			address &= (mMromSize - 1);
		}
		return mMromData[(address >> 1) & mMromDataMask];
	}

	public uint16 ReadRom(uint32 address, bool useDebugger)
	{
		uint32 romAddr;
		if (!useDebugger) romAddr = MromBurstAddr(address);
		else romAddr = address & 0x1fffffe;
		uint16 half = MromRead(romAddr);
		if (!useDebugger) mMromPageAddr = (mMromPageAddr + 1) & 0xffff;

		if (mHasEeprom && (address & mEepromMask) == mEepromTest) return EepromReadBit() ? (uint16)1 : (uint16)0;
		if (mHasRtc)
		{
			if ((address & 0x1fffffe) == 0xc4) return GpioReadData();
			if ((address & 0x1fffffe) == 0xc6) return GpioReadDirection();
			if ((address & 0x1fffffe) == 0xc8) return GpioReadControl();
		}
		return half;
	}

	public uint8 ReadBackup(uint32 address)
	{
		uint8 b = 0xff;
		if (mHasSram) b = mSram[address & mSramMask];
		if (mHasFlash) b = FlashRead((uint16)address);
		return b;
	}

	public void WriteRom(uint32 address, uint16 half)
	{
		uint32 romAddr = MromBurstAddr(address);
		// MROM::write does nothing
		mMromPageAddr = (mMromPageAddr + 1) & 0xffff;
		if (mHasEeprom && (address & mEepromMask) == mEepromTest) { EepromWriteBit((half & 1) != 0); return; }
		if (mHasRtc)
		{
			if ((address & 0x1fffffe) == 0xc4) { GpioWriteData(half); return; }
			if ((address & 0x1fffffe) == 0xc6) { GpioWriteDirection(half); return; }
			if ((address & 0x1fffffe) == 0xc8) { GpioWriteControl(half); return; }
		}
	}

	public void WriteBackup(uint32 address, uint8 b)
	{
		if (mHasSram) { mSram[address & mSramMask] = b; return; }
		if (mHasFlash) FlashWrite((uint16)address, b);
	}

	// ---- eeprom.cpp ------------------------------------------------------------------------

	bool EepromReadAt(uint32 address) => (mEeprom[address >> 3] & (0x80 >> (int)(address & 7))) != 0;

	void EepromWriteAt(uint32 address, bool bit)
	{
		if (!bit) mEeprom[address >> 3] &= (uint8)~(0x80 >> (int)(address & 7));
		else mEeprom[address >> 3] |= (uint8)(0x80 >> (int)(address & 7));
	}

	bool EepromReadBit()
	{
		bool bit = true;

		// EEPROM size auto-detection
		if (mEepromBits == 0 && mEepromMode == .ReadAddress)
		{
			mEepromAddressBits--;
			mEepromBits = mEepromAddressBits == 6 ? 6U : 14U;
			mEepromSize = mEepromAddressBits == 6 ? 512U : 8192U;
			mEepromMode = .ReadData;
			mEepromOffset = 0;
			// fallthrough
		}

		if (mEepromMode == .ReadData)
		{
			if (mEepromOffset >= 4) bit = EepromReadAt(mEepromAddress * 64 + (mEepromOffset - 4));
			if (++mEepromOffset == 68) mEepromMode = .Wait;
		}
		return bit;
	}

	void EepromWriteBit(bool bit)
	{
		if (mEepromMode == .Wait)
		{
			if (bit) mEepromMode = .Command;
		}
		else if (mEepromMode == .Command)
		{
			if (!bit) mEepromMode = .WriteAddress;
			if (bit) mEepromMode = .ReadAddress;
			mEepromOffset = 0;
			mEepromAddress = 0;
			mEepromAddressBits = 0;
		}
		else if (mEepromMode == .ReadAddress)
		{
			mEepromAddress = (mEepromAddress << 1) | (bit ? 1U : 0U);
			mEepromAddressBits++;
			if (++mEepromOffset == mEepromBits)
			{
				mEepromMode = .ReadValidate;
				mEepromOffset = 0;
			}
		}
		else if (mEepromMode == .ReadValidate)
		{
			// bit == 1 would be invalid
			mEepromMode = .ReadData;
		}
		else if (mEepromMode == .WriteAddress)
		{
			mEepromAddress = (mEepromAddress << 1) | (bit ? 1U : 0U);
			if (++mEepromOffset == mEepromBits)
			{
				mEepromMode = .WriteData;
				mEepromOffset = 0;
			}
		}
		else if (mEepromMode == .WriteData)
		{
			EepromWriteAt(mEepromAddress * 64 + mEepromOffset, bit);
			if (++mEepromOffset == 64)
				mEepromMode = .WriteValidate;
		}
		else if (mEepromMode == .WriteValidate)
		{
			// bit == 1 would be invalid
			mEepromMode = .Wait;
		}
	}

	void EepromPower()
	{
		mEepromMode = .Wait;
		mEepromOffset = 0;
		mEepromAddress = 0;
	}

	// ---- flash.cpp -------------------------------------------------------------------------
	// Dev.ID   Size    Blocks  Manufacturer
	// 0xd4bf   64KB   16x4096  SST        0x1cc2   64KB   16x4096  Macronix     0x1b32   64KB   16x4096  Panasonic
	// 0x3d1f   64KB  512x 128  Atmel      0x1362  128KB   32x4096  Sanyo        0x09c2  128KB   32x4096  Macronix

	uint8 FlashRead(uint16 address)
	{
		if (mFlashIdMode)
		{
			if (address == 0x0000) return (uint8)(mFlashId >> 0);
			if (address == 0x0001) return (uint8)(mFlashId >> 8);
			return 0;
		}
		return mFlash[(mFlashBank << 16) | address];
	}

	public static bool sTrace;
	public static int sTraceCount;

	void FlashWrite(uint16 address, uint8 b)
	{
		if (sTrace && sTraceCount < 60) { sTraceCount++; Console.WriteLine($"flash write {address:X4} = {b:X2} (bank {mFlashBank} idmode {mFlashIdMode} erase {mFlashEraseMode} hi {mFlashUnlockHi} lo {mFlashUnlockLo} wsel {mFlashWriteSelect} bsel {mFlashBankSelect}) pc={mGba.mCpu.R(15):X8}"); }
		if (mFlashBankSelect)
		{
			mFlashBankSelect = false;
			// bank select is only applicable on 128KB chips
			if (address == 0x0000) mFlashBank = (b & 1) != 0 && mFlashSize > 64 * 1024 ? 1U : 0U;
			return;
		}

		if (mFlashWriteSelect)
		{
			// Atmel writes 128 bytes per command; all others write 1 byte per command
			if (mFlashId != 0x3d1f || (address & 0x007f) == 0x007f) mFlashWriteSelect = false;
			mFlash[(mFlashBank << 16) | address] = b;
			return;
		}

		if (b == 0xaa && address == 0x5555) { mFlashUnlockHi = true; return; }
		if (b == 0x55 && address == 0x2aaa) { mFlashUnlockLo = true; return; }

		if (mFlashUnlockHi && mFlashUnlockLo)
		{
			mFlashUnlockHi = false;
			mFlashUnlockLo = false;

			if (b == 0x10 && address == 0x5555)
			{
				if (mFlashEraseMode)
				{
					mFlashEraseMode = false;
					for (uint32 n < mFlashSize) mFlash[n] = 0xff;
				}
			}
			if (b == 0x30 && (address & 0x0fff) == 0x0000)
			{
				// command only valid for non-Atmel chips
				if (mFlashEraseMode && mFlashId != 0x3d1f)
				{
					mFlashEraseMode = false;
					uint32 offset = (mFlashBank << 16) | (address & ~4095U);
					for (uint32 n < 4096) mFlash[offset++] = 0xff;
				}
			}
			if (b == 0x80 && address == 0x5555) mFlashEraseMode = true;
			if (b == 0x90 && address == 0x5555) mFlashIdMode = true;
			if (b == 0xa0 && address == 0x5555) mFlashWriteSelect = true;
			if (b == 0xb0 && address == 0x5555) mFlashBankSelect = true;
			if (b == 0xf0 && address == 0x5555) mFlashIdMode = false;
		}
	}

	void FlashPower()
	{
		mFlashUnlockHi = false;
		mFlashUnlockLo = false;
		mFlashIdMode = false;
		mFlashBankSelect = false;
		mFlashWriteSelect = false;
		mFlashBank = 0;
	}

	// ---- gpio.cpp --------------------------------------------------------------------------

	uint16 GpioReadData()
	{
		if (!mGpioReadEnable) return 0;
		mGba.mCpu.mThread.Synchronize(mRtc.mThread);
		uint32 d = mGpioLatch & mGpioDirection;
		if ((mGpioDirection & 2) == 0) d = (d & ~2U) | (mRtc.ReadSIO() ? 2U : 0U);
		return (uint16)d;
	}

	uint16 GpioReadDirection()
	{
		if (!mGpioReadEnable) return 0;
		return (uint16)mGpioDirection;
	}

	uint16 GpioReadControl() => mGpioReadEnable ? (uint16)1 : (uint16)0;

	void GpioWriteData(uint16 d)
	{
		mGba.mCpu.mThread.Synchronize(mRtc.mThread);
		mGpioLatch = d & 15;
		if ((mGpioDirection & 1) != 0) mRtc.WriteSCK((mGpioLatch & 1) != 0);
		if ((mGpioDirection & 4) != 0) mRtc.WriteCS(((mGpioLatch >> 2) & 1) != 0);
		if ((mGpioDirection & 2) != 0) mRtc.WriteSIO(((mGpioLatch >> 1) & 1) != 0);
	}

	void GpioWriteDirection(uint16 d) { mGpioDirection = d & 15; }
	void GpioWriteControl(uint16 d) { mGpioReadEnable = (d & 1) != 0; }
}
