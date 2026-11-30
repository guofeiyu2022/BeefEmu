// Copyright (c) 2004-2025 ares team, Near et al.
// Licensed under the ISC license; see ../../LICENSE-ares.txt.
// Port of ares/n64/cartridge (cartridge.cpp, joybus.cpp, RomDevice) and the relevant parts of
// mia/medium/nintendo-64.cpp (byte-order normalisation, IPL2 checksum based CIC detection, region).
// Saves: EEPROM (joybus), SRAM and Flash; RTC / ISViewer / Controller Pak are not implemented.
using System;
using System.IO;
using System.Collections;

namespace BeefEmu.N64;

class Cartridge : IPiDevice
{
	N64System mSys;

	// save hardware (type chosen by game ID, see CartSaveDb)
	uint8* mEeprom;
	uint32 mEepromSize;
	bool mEepromBusy;
	CartSram mSram;
	CartFlash mFlash;
	String mSaveBase = new .() ~ delete _;

	// program.rom, big-endian (z64) byte order, size & ~7 like Memory::Readable16::allocate
	uint8* mRom;
	public uint32 mRomSize;
	uint32 mFileSize;

	public String mTitle = new .() ~ delete _;
	public String mRegion = new .() ~ delete _;
	public String mCic = new .() ~ delete _;
	public String mId = new .() ~ delete _;
	public bool mLoaded;

	public this(N64System sys) { mSys = sys; }

	public ~this()
	{
		Unload();
	}

	public void Unload()
	{
		mSys.mPi.Detach(this);
		if (mSram != null) mSys.mPi.Detach(mSram);
		if (mFlash != null) mSys.mPi.Detach(mFlash);
		delete mSram; mSram = null;
		delete mFlash; mFlash = null;
		if (mEeprom != null) Internal.StdFree(mEeprom);
		mEeprom = null;
		mEepromSize = 0;
		if (mRom != null) Internal.StdFree(mRom);
		mRom = null;
		mRomSize = 0;
		mLoaded = false;
	}

	public uint8* RomData => mRom;
	public bool IsPal => mRegion == "PAL";

	public uint32 RomWord(uint32 offset)
	{
		if (offset + 4 > mRomSize) return 0;
		return (uint32)mRom[offset] << 24 | (uint32)mRom[offset + 1] << 16 | (uint32)mRom[offset + 2] << 8 | mRom[offset + 3];
	}

	static uint32 RotL(uint32 value, uint32 shift) => (value << (int)shift) | (value >> (int)((-(int32)shift) & 31));
	static uint32 RotR(uint32 value, uint32 shift) => (value >> (int)shift) | (value << (int)((-(int32)shift) & 31));

	static uint32 Csum(uint32 a0In, uint32 a1In, uint32 a2)
	{
		var a0 = a0In;
		var a1 = a1In;
		if (a1 == 0) a1 = a2;
		uint64 prod = (uint64)a0 * (uint64)a1;
		uint32 hi = (uint32)(prod >> 32);
		uint32 lo = (uint32)prod;
		uint32 diff = hi - lo;
		return diff != 0 ? diff : a0;
	}

	static uint32 ReadM32(uint8* p, ref uint32 pos)
	{
		uint32 v = (uint32)p[pos] << 24 | (uint32)p[pos + 1] << 16 | (uint32)p[pos + 2] << 8 | p[pos + 3];
		pos += 4;
		return v;
	}

	// mia Nintendo64::ipl2checksum(seed, rom): `rom` points at IPL3 (ROM + 0x40, 0xfc0 bytes), big-endian
	public static uint64 Ipl2Checksum(uint32 seed, uint8* rom)
	{
		uint32 pos = 0;
		// create the initialization data
		uint32 init = 0x6c078965 * (seed & 0xff) + 1;
		uint32 data = ReadM32(rom, ref pos);
		init ^= data;

		// copy to the state
		uint32[16] state = ?;
		for (int i < 16) state[i] = init;

		uint32 dataNext = data, dataLast;
		uint32 loop = 0;
		while (true)
		{
			loop++;
			dataLast = data;
			data = dataNext;

			state[0] += Csum(1007 - loop, data, loop);
			state[1] = Csum(state[1], data, loop);
			state[2] ^= data;
			state[3] += Csum(data + 5, 0x6c078965, loop);
			state[9] = (dataLast < data) ? Csum(state[9], data, loop) : state[9] + data;
			state[4] += RotR(data, dataLast & 0x1f);
			state[7] = Csum(state[7], RotL(data, dataLast & 0x1f), loop);
			state[6] = (data < state[6]) ? (state[3] + state[6]) ^ (data + loop) : (state[4] + data) ^ state[6];
			state[5] += RotL(data, dataLast >> 27);
			state[8] = Csum(state[8], RotR(data, dataLast >> 27), loop);

			if (loop == 1008) break;

			dataNext = ReadM32(rom, ref pos);
			state[15] = Csum(Csum(state[15], RotL(data, dataLast >> 27), loop), RotL(dataNext, data >> 27), loop);
			state[14] = Csum(Csum(state[14], RotR(data, dataLast & 0x1f), loop), RotR(dataNext, data & 0x1f), loop);
			state[13] += RotR(data, data & 0x1f) + RotR(dataNext, dataNext & 0x1f);
			state[10] = Csum(state[10] + data, dataNext, loop);
			state[11] = Csum(state[11] ^ data, dataNext, loop);
			state[12] += state[8] ^ data;
		}

		uint32[4] buf = ?;
		for (int i < 4) buf[i] = state[0];

		for (loop = 0; loop < 16; loop++)
		{
			data = state[loop];
			uint32 tmp = buf[0] + RotR(data, data & 0x1f);
			buf[0] = tmp;
			buf[1] = data < tmp ? buf[1] + data : Csum(buf[1], data, loop);

			tmp = (data & 0x02) >> 1;
			uint32 tmp2 = data & 0x01;
			buf[2] = tmp == tmp2 ? buf[2] + data : Csum(buf[2], data, loop);
			buf[3] = tmp2 == 1 ? buf[3] ^ data : Csum(buf[3], data, loop);
		}

		uint64 checksum = (uint64)Csum(buf[0], buf[1], 16) << 32;
		checksum |= buf[3] ^ buf[2];
		return checksum & 0xffff'ffff'ffffUL;
	}

	// mia Nintendo64::cic_detect(ipl3)
	public static void CicDetect(uint8* ipl3, String cic)
	{
		cic.Clear();
		bool ntsc = true;

		uint64 c = Ipl2Checksum(0x3F, ipl3);
		if (c == 0x45cc73ee317aUL) cic.Set("CIC-NUS-6101");
		else if (c == 0x44160ec5d9afUL) cic.Set("CIC-NUS-7102");
		else if (c == 0xa536c0f1d859UL) cic.Set(ntsc ? "CIC-NUS-6102" : "CIC-NUS-7101");
		if (cic.Length != 0) return;

		if (Ipl2Checksum(0x78, ipl3) == 0x586fd4709867UL) { cic.Set(ntsc ? "CIC-NUS-6103" : "CIC-NUS-7103"); return; }
		if (Ipl2Checksum(0x91, ipl3) == 0x8618a45bc2d3UL) { cic.Set(ntsc ? "CIC-NUS-6105" : "CIC-NUS-7105"); return; }
		if (Ipl2Checksum(0x85, ipl3) == 0x2bbad4e6eb74UL) { cic.Set(ntsc ? "CIC-NUS-6106" : "CIC-NUS-7106"); return; }
		if (Ipl2Checksum(0xac, ipl3) == 0x93e983a8f152UL) { cic.Set("CIC-NUS-5101"); return; }
		c = Ipl2Checksum(0xdd, ipl3);
		if (c == 0x32b294e2ab90UL) cic.Set("CIC-NUS-8303");
		else if (c == 0x6ee8d9e84970UL) cic.Set("CIC-NUS-8401");
		else if (c == 0x083c6c77e0b1UL) cic.Set("CIC-NUS-5167");
		else if (c == 0x05ba2ef0a5f1UL) cic.Set("CIC-NUS-DDUS");
	}

	// Takes ownership of nothing: copies `data` (the file) into the cartridge, normalising the byte order.
	// mia Nintendo64::analyze + Cartridge::connect
	public bool Load(Span<uint8> file, String error)
	{
		if (file.Length < 0x1000)
		{
			error.AppendF("ROM is too small ({} bytes, minimum 4096)", file.Length);
			return false;
		}

		Unload();
		mFileSize = (uint32)file.Length;
		mRomSize = mFileSize & ~7U;
		mRom = (uint8*)Internal.StdMalloc(mFileSize + 8);
		Internal.MemSet(mRom, 0, mFileSize + 8);
		Internal.MemCpy(mRom, file.Ptr, file.Length);

		// byte order by the header magic: z64 80 37 12 40, v64 37 80 40 12, n64 40 12 37 80
		uint32 magic = (uint32)mRom[0] << 24 | (uint32)mRom[1] << 16 | (uint32)mRom[2] << 8 | mRom[3];
		if (magic == 0x37804012)
		{
			for (uint32 i = 0; i + 1 < mFileSize; i += 2)
			{
				let t = mRom[i]; mRom[i] = mRom[i + 1]; mRom[i + 1] = t;
			}
		}
		else if (magic == 0x40123780)
		{
			for (uint32 i = 0; i + 3 < mFileSize; i += 4)
			{
				let t0 = mRom[i]; let t1 = mRom[i + 1];
				mRom[i] = mRom[i + 3]; mRom[i + 1] = mRom[i + 2]; mRom[i + 2] = t1; mRom[i + 3] = t0;
			}
		}

		CicDetect(&mRom[0x40], mCic);
		if (mCic.Length == 0)
		{
			mCic.Set("CIC-NUS-6102"); // no match is found. Fallback to CIC 6102, big-endian.
		}

		char8 regionCode = (char8)mRom[0x3e];
		mRegion.Set("NTSC");
		switch (regionCode)
		{
		case 'D', 'F', 'H', 'I', 'L', 'P', 'S', 'U', 'W', 'X', 'Y', 'Z': mRegion.Set("PAL");
		case (char8)0: mRegion.Set("NTSC,PAL,MPAL"); // region free (respect user preference)
		default:
		}

		if (mRegion != "NTSC")
		{
			// convert CIC to the PAL variant
			if (mCic == "CIC-NUS-6102") mCic.Set("CIC-NUS-7101");
			if (mCic == "CIC-NUS-6103") mCic.Set("CIC-NUS-7103");
			if (mCic == "CIC-NUS-6105") mCic.Set("CIC-NUS-7105");
			if (mCic == "CIC-NUS-6106") mCic.Set("CIC-NUS-7106");
		}
		// ares keeps "NTSC,PAL,MPAL" as region-free and the console decides; this port treats it as NTSC.

		mTitle.Clear();
		for (int i < 20)
		{
			let ch = mRom[0x20 + i];
			if (ch >= 0x20 && ch < 0x7f) mTitle.Append((char8)ch);
		}
		mTitle.TrimEnd();
		mId.Clear();
		mId.Append((char8)mRom[0x3b]);
		mId.Append((char8)mRom[0x3c]);
		mId.Append((char8)mRom[0x3d]);

		mSys.mPi.Attach(this, 0);

		// save type (mia Nintendo64::analyze)
		int kind = 0;
		uint32 size = 0;
		bool mx = false;
		CartSaveDb.Lookup(mId, out kind, out size, out mx);
		char8 rc = regionCode;
		uint8 revision = mRom[0x3f];
		if (mId == "NSM" || mId == "NWR") { kind = 1; size = 512; }
		else if (mId == "NK4") { if (rc == 'J' && revision < 2) { kind = 2; size = 32768; } else { kind = 1; size = 2048; } }
		else if (mId == "NDK" && rc == 'J') { kind = 1; size = 512; }
		else if (mId == "NWT" && rc == 'J') { kind = 1; size = 512; }
		else if (mId == "N3H" && rc == 'J') { kind = 2; size = 32768; }
		else if ((mId == "ND3" || mId == "ND4") && rc == 'J') { kind = 1; size = 2048; }
		if (mId[1] == 'E' && mId[2] == 'D')
		{
			// homebrew header flag (libdragon / Everdrive)
			uint8 config = mRom[0x3f] >> 4;
			switch (config)
			{
			case 1: kind = 1; size = 512;
			case 2: kind = 1; size = 2048;
			case 3: kind = 2; size = 32768;
			case 4: kind = 2; size = 98304;
			case 5: kind = 3; size = 131072;
			case 6: kind = 2; size = 131072;
			default:
			}
		}
		if (kind == 1)
		{
			mEepromSize = size;
			mEeprom = (uint8*)Internal.StdMalloc(size);
			Internal.MemSet(mEeprom, 0xff, size);
		}
		else if (kind == 2)
		{
			mSram = new CartSram(size);
			mSys.mPi.Attach(mSram, 1);
		}
		else if (kind == 3)
		{
			mFlash = new CartFlash(mSys, size, mx);
			mSys.mPi.Attach(mFlash, 1);
		}

		mLoaded = true;
		return true;
	}

	public void Power()
	{
		mEepromBusy = false;
		if (mFlash != null) mFlash.Power();
	}

	public void EepromFinish() { mEepromBusy = false; }
	public void FlashFinish() { if (mFlash != null) mFlash.Finish(); }

	public bool HasSave => mEeprom != null || mSram != null || mFlash != null;

	public void DescribeSave(String s)
	{
		if (mEeprom != null) s.AppendF("EEPROM {} bytes", mEepromSize);
		else if (mSram != null) s.AppendF("SRAM {} bytes", mSram.mSize);
		else if (mFlash != null) s.AppendF("Flash {} bytes", mFlash.mSize);
		else s.Append("no save");
	}

	// Save files sit next to the ROM: .eep (EEPROM), .sra (SRAM), .fla (Flash); raw big-endian bytes.
	void SavePath(String result, String ext) { Path.ChangeExtension(mSaveBase, ext, result); }

	static void LoadFile(StringView path, uint8* data, uint32 size)
	{
		var buf = scope List<uint8>();
		if (File.ReadAll(path, buf) case .Err) return;
		uint32 n = Math.Min((uint32)buf.Count, size);
		if (n > 0) Internal.MemCpy(data, buf.Ptr, n);
	}

	static void SaveFile(StringView path, uint8* data, uint32 size)
	{
		var fs = scope FileStream();
		if (fs.Open(path, .Create, .Write) case .Err) return;
		fs.TryWrite(Span<uint8>(data, size));
	}

	public void LoadSaves(StringView romPath)
	{
		mSaveBase.Set(romPath);
		String p = scope .();
		if (mEeprom != null) { SavePath(p, ".eep"); LoadFile(p, mEeprom, mEepromSize); }
		if (mSram != null) { SavePath(p, ".sra"); LoadFile(p, mSram.mData, mSram.mSize); }
		if (mFlash != null) { SavePath(p, ".fla"); LoadFile(p, mFlash.mData, mFlash.mSize); }
	}

	public void SaveFiles()
	{
		if (mSaveBase.IsEmpty) return;
		String p = scope .();
		if (mEeprom != null) { SavePath(p, ".eep"); SaveFile(p, mEeprom, mEepromSize); }
		if (mSram != null) { SavePath(p, ".sra"); SaveFile(p, mSram.mData, mSram.mSize); }
		if (mFlash != null) { SavePath(p, ".fla"); SaveFile(p, mFlash.mData, mFlash.mSize); }
	}

	// ---- PIDevice (RomDevice : PIDeviceMemory) ----
	uint32 mViewOffset;

	public bool PiAddress(uint32 address, PiTiming timing)
	{
		// timing.fasterThan(min) with min = {0, 0, 0} is always true
		if (address < 0x1000'0000 || address >= 0x1000'0000 + mRomSize) return false;
		mViewOffset = address - 0x1000'0000;
		return true;
	}

	public int32 PiReadHalf(PiTiming timing)
	{
		if (mViewOffset >= mRomSize) return -1;
		uint16 data = (uint16)((uint32)mRom[mViewOffset] << 8 | mRom[mViewOffset + 1]);
		mViewOffset += 2;
		return data;
	}

	public void PiWriteHalf(uint16 data, PiTiming timing)
	{
		// ROM is not writable; the offset still advances
		if (mViewOffset >= mRomSize) return;
		mViewOffset += 2;
	}

	// joybus.cpp: cartridge EEPROM (RTC is not implemented: those commands are invalid)
	public uint32 JoybusComm(uint32 send, uint32 recv, uint8* input, uint8* output)
	{
		bool valid = false;
		if (mEepromSize == 512 || mEepromSize == 2048)
		{
			// status
			if (input[0] == 0x00 || input[0] == 0xff)
			{
				output[0] = 0x00;
				output[1] = mEepromSize == 512 ? 0x80 : 0xc0;
				output[2] = mEepromBusy ? 0x80 : 0x00;
				valid = true;
			}

			// read EEPROM
			if (input[0] == 0x04 && send >= 2)
			{
				uint32 address = (uint32)input[1] * 8;
				for (uint32 i = 0; i < recv; i++)
				{
					output[i] = !mEepromBusy ? (address < mEepromSize ? mEeprom[address] : 0xff) : 0xff;
					address++;
				}
				valid = true;
			}

			// write EEPROM
			if (input[0] == 0x05 && send >= 2 && recv >= 1)
			{
				output[0] = mEepromBusy ? 0x80 : 0x00;
				valid = true;
				if (!mEepromBusy)
				{
					uint32 address = (uint32)input[1] * 8;
					for (uint32 i = 0; i < send - 2; i++)
					{
						if (address < mEepromSize) mEeprom[address] = input[2 + i];
						address++;
					}
					mEepromBusy = true;
					mSys.mQueue.Insert(QueueEvent.EEPROM_Write, 187500 * 6); // 6 ms
				}
			}
		}
		return valid ? 1U : 0U;
	}
}
