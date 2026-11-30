// Copyright (c) 2004-2025 ares team, Near et al.
// Licensed under the ISC license; see ../../LICENSE-ares.txt.
// Ports of ares/n64/rdram (rdram.cpp/hpp, io.cpp, hidden.hpp) and ares/n64/ri (ri.cpp, io.cpp).
// RDRAM memory is stored as logical big-endian 32-bit words (ares: Memory::Writable, lsb layout, which
// keeps host-order words and addresses bytes with ^3 / halves with ^2 -- the same logical view).
using System;

namespace BeefEmu.N64;

// ares RI (RDRAM Interface), ri/ri.hpp + ri/io.cpp
class Ri
{
	N64System mSys;

	public uint32 mMode, mConfig, mCurrentLoad, mSelect, mRefresh, mLatency, mError, mBankStatus;
	public bool mCurrentLoaded;

	public this(N64System sys) { mSys = sys; }

	public void Power()
	{
		mMode = mConfig = mCurrentLoad = mSelect = mRefresh = mLatency = mError = mBankStatus = 0;
		mCurrentLoaded = false;
	}

	public bool Active => mCurrentLoaded && mSelect == 0x14;
	public void AckError() { mError |= 1; }

	public uint32 ReadWord(uint32 address)
	{
		let index = (address & 0x1f) >> 2;
		uint32 data = 0;
		switch (index)
		{
		case 0: data = mMode;   // RI_MODE
		case 1: data = mConfig; // RI_CONFIG
		case 2: // RI_CURRENT_LOAD (write-only; unintended read returns mixed bits)
			data |= mError & 1;
			data |= 1 << 1;
			data |= 1 << 2;
			data |= mMode & (1 << 3);
			data |= mSelect & (1 << 4);
		case 3: data = mSelect;     // RI_SELECT
		case 4: data = mRefresh;    // RI_REFRESH
		case 5: data = mLatency;    // RI_LATENCY
		case 6: data = mError;      // RI_ERROR
		case 7: data = mBankStatus; // RI_BANK_STATUS
		}
		return data;
	}

	public void WriteWord(uint32 address, uint32 data)
	{
		let index = (address & 0x1f) >> 2;
		switch (index)
		{
		case 0: mMode = data;
		case 1: mConfig = data;
		case 2:
			mCurrentLoad = data;
			mCurrentLoaded = true;
		case 3: mSelect = data;
		case 4: mRefresh = data;
		case 5: mLatency = data;
		case 6: mError = 0;
		case 7: mBankStatus = 0x00ff;
		}
	}
}

// ares RDRAM: the memory array (RDRAM::Writable) plus the RAMBUS chip registers (io.cpp)
class Rdram
{
	public struct Chip
	{
		public bool present;
		public bool enable;
		public bool autoCurrent;
		public uint16 deviceID;
		public uint8 writeDelay; // n3
		public uint8 cci;        // n6
		public uint8 ccInternal;
		public uint8 ccLow;
		public uint8 ccHigh;
		public uint32 deviceType, deviceIDReg, delay, mode, refreshInterval, refreshRow, rasInterval, minInterval;
		public uint32 addressSelect, deviceManufacturer, currentControl, row;
	}

	N64System mSys;
	public Chip[4] mChips;
	public bool mMapIdentity;

	uint32* mData;
	void* mDataRaw, mHiddenRaw; // malloc blocks behind the page-aligned mData / mHidden (the GPU may import them as host memory)
	uint8* mHidden; // HiddenRAM: 2 bits of the 9th RDRAM bit per 16-bit... (hidden.hpp); allocated here, ares never does
	public uint32 mSize;
	uint32 mMask;

	public this(N64System sys) { mSys = sys; }

	// raw views for the RDP renderer (big-endian words as native uint32; one hidden byte per halfword)
	public uint32* Data => mData;
	public uint8* HiddenData => mHidden;

	public ~this()
	{
		Unload();
	}

	public void Unload()
	{
		if (mDataRaw != null) Internal.StdFree(mDataRaw);
		if (mHiddenRaw != null) Internal.StdFree(mHiddenRaw);
		mDataRaw = null;
		mHiddenRaw = null;
		mData = null;
		mHidden = null;
		mSize = 0;
	}

	public void Load(bool expansionPak)
	{
		Unload();
		mSize = expansionPak ? 8 * 1024 * 1024 : 4 * 1024 * 1024;
		mMask = mSize - 1; // size is a power of two
		const int Page = 65536; // generous: imported host memory must be aligned to the driver's minImportedHostPointerAlignment
		mDataRaw = Internal.StdMalloc(mSize + Page);
		mHiddenRaw = Internal.StdMalloc(mSize / 2 + Page);
		mData = (uint32*)(void*)(((int)mDataRaw + Page - 1) & ~(Page - 1));
		mHidden = (uint8*)(void*)(((int)mHiddenRaw + Page - 1) & ~(Page - 1));
		Internal.MemSet(mData, 0, mSize);
		Internal.MemSet(mHidden, 0, mSize / 2);
	}

	public void Power()
	{
		Internal.MemSet(mData, 0, mSize);
		Internal.MemSet(mHidden, 0, mSize / 2);
		uint32 count = mSys.mExpansionPak ? 4 : 2;
		for (uint32 n < 4)
		{
			mChips[n] = default;
			var chip = ref mChips[n];
			chip.present = n < count;
			if (!chip.present) continue;
			chip.deviceType = 0xb419'0010;
			chip.deviceManufacturer = 0x0000'0500;
			chip.delay = 0x0000'0023; // WriteDelay=4, WriteBits=3
			chip.writeDelay = 4;
			chip.deviceID = 0;
			chip.deviceIDReg = 0;
			chip.ccLow = (uint8)(8 + (mSys.Rand() & 3));
			chip.ccHigh = (uint8)(14 + (mSys.Rand() & 3));
			if (chip.ccHigh <= chip.ccLow) chip.ccHigh = chip.ccLow + 1;
		}
		mMapIdentity = false;
	}

	// ---- raw memory (Memory::Writable) ----
	public uint64 RawRead(int size, uint32 address)
	{
		switch (size)
		{
		case Sz.Byte: return (mData[(address & mMask) >> 2] >> (24 - 8 * (int)(address & 3))) & 0xff;
		case Sz.Half: return (mData[(address & mMask) >> 2] >> (16 - 8 * (int)(address & 2))) & 0xffff;
		case Sz.Word: return mData[(address & mMask & ~3U) >> 2];
		default:
			uint64 upper = mData[(address & mMask & ~3U) >> 2];
			uint64 lower = mData[(((uint32)(address + 4)) & mMask & ~3U) >> 2];
			return upper << 32 | lower;
		}
	}

	public void RawWrite(int size, uint32 address, uint64 value)
	{
		switch (size)
		{
		case Sz.Byte:
			let shift = 24 - 8 * (int)(address & 3);
			let i = (address & mMask) >> 2;
			mData[i] = (mData[i] & ~(0xffU << shift)) | ((uint32)(value & 0xff) << shift);
		case Sz.Half:
			let shift = 16 - 8 * (int)(address & 2);
			let i = (address & mMask) >> 2;
			mData[i] = (mData[i] & ~(0xffffU << shift)) | ((uint32)(value & 0xffff) << shift);
		case Sz.Word:
			mData[(address & mMask & ~3U) >> 2] = (uint32)value;
		default:
			mData[(address & mMask & ~3U) >> 2] = (uint32)(value >> 32);
			mData[(((uint32)(address + 4)) & mMask & ~3U) >> 2] = (uint32)value;
		}
	}

	[Inline] uint32 RawWord(uint32 address) => mData[(address & mMask & ~3U) >> 2];
	[Inline] void RawSetWord(uint32 address, uint32 value) { mData[(address & mMask & ~3U) >> 2] = value; }

	// ---- HiddenRAM (hidden.hpp) ----
	uint32 HiddenNibble(uint32 address)
	{
		uint8* h = &mHidden[address >> 1];
		return (uint32)(h[0] & 3) << 2 | (uint32)(h[1] & 3);
	}

	void HiddenWriteBit(uint32 address, uint32 value)
	{
		let shift = 1 - (int)(address & 1);
		uint8* h = &mHidden[address >> 1];
		*h = (uint8)((*h & ~(1 << shift)) | ((value & 1) << shift));
	}

	void HiddenUpdate(int size, uint32 address, uint64 value)
	{
		uint8* h = &mHidden[address >> 1];
		switch (size)
		{
		case Sz.Byte:
			if ((address & 1) != 0) HiddenWriteBit(address, (uint32)(value & 1));
			else HiddenWriteBit(address, 0);
		case Sz.Half: h[0] = (uint8)((value & 1) * 3);
		case Sz.Word:
			h[0] = (uint8)((value >> 16 & 1) * 3);
			h[1] = (uint8)((value & 1) * 3);
		default:
			h[0] = (uint8)((value >> 48 & 1) * 3);
			h[1] = (uint8)((value >> 32 & 1) * 3);
			h[2] = (uint8)((value >> 16 & 1) * 3);
			h[3] = (uint8)((value >> 0 & 1) * 3);
		}
	}

	void HiddenEbusScatter(int size, uint32 address, uint64 value)
	{
		switch (size)
		{
		case Sz.Byte: HiddenWriteBit(address, (address & 3) == 3 ? (uint32)(value & 1) : 0);
		case Sz.Half:
			if ((address & 2) != 0)
			{
				HiddenWriteBit(address + 0, (uint32)(value >> 1 & 1));
				HiddenWriteBit(address + 1, (uint32)(value >> 0 & 1));
			}
			else
			{
				HiddenWriteBit(address + 0, 0);
				HiddenWriteBit(address + 1, 0);
			}
		case Sz.Word:
			HiddenWriteBit(address + 0, (uint32)(value >> 3 & 1));
			HiddenWriteBit(address + 1, (uint32)(value >> 2 & 1));
			HiddenWriteBit(address + 2, (uint32)(value >> 1 & 1));
			HiddenWriteBit(address + 3, (uint32)(value >> 0 & 1));
		default:
			HiddenEbusScatter(Sz.Word, address + 0, value >> 32);
			HiddenEbusScatter(Sz.Word, address + 4, value >> 0);
		}
	}

	void HiddenUpdateWords4(uint32 address, uint32* value)
	{
		uint8* h = &mHidden[address >> 1];
		for (int n < 4)
		{
			h[n * 2 + 0] = (uint8)((value[n] >> 16 & 1) * 3);
			h[n * 2 + 1] = (uint8)((value[n] >> 0 & 1) * 3);
		}
	}

	// ---- RDRAM::Writable wrappers (rdram.hpp) ----
	bool Translate(uint32 address, out uint32 mapped)
	{
		mapped = 0;
		if (!mSys.mRi.Active) return false;
		for (uint32 n < 4)
		{
			let chip = ref mChips[n];
			if (!chip.present || !chip.enable) continue;
			if ((uint32)(chip.deviceID >> 1) != (address >> 21)) continue;
			mapped = n * 2 * 1024 * 1024 + (address & 0x1f'ffff);
			return true;
		}
		return false;
	}

	uint64 Degrade(uint32 address, uint64 value, uint32 chipIndex)
	{
		let chip = ref mChips[chipIndex];
		if (chip.cci >= chip.ccHigh) return value;
		if (chip.cci <= chip.ccLow) return 0;

		uint32 span = (uint32)chip.ccHigh - chip.ccLow;
		uint32 progress = (uint32)(chip.cci - chip.ccLow) * 256 / span;
		uint64 result = 0;
		for (int bit < 64)
		{
			if (((value >> bit) & 1) == 0) continue;
			if ((mSys.Rand() & 255) < progress) result |= 1UL << bit;
		}
		return result;
	}

	bool IsHwDevice(RBusDevice device) => device != .ARES_DEBUGGER;

	// RDRAM::Writable::read<Size>(address, device)
	public uint64 Read(int size, uint32 address, RBusDevice device)
	{
		if (!mMapIdentity)
		{
			uint32 mapped;
			if (!Translate(address, out mapped))
			{
				if (IsHwDevice(device)) mSys.mRi.AckError();
				return 0;
			}
			uint32 chipIndex = mapped / (2 * 1024 * 1024);
			uint64 value = RawRead(size, mapped);
			return Degrade(mapped, value, chipIndex);
		}
		if (address >= mSize) return 0;
		return RawRead(size, address);
	}

	// RDRAM::Writable::ebusRead<Size>(address)
	public uint64 EbusRead(int size, uint32 address)
	{
		uint32 mapped = address;
		if (!mMapIdentity)
		{
			uint32 m;
			if (!Translate(address, out m))
			{
				mSys.mRi.AckError();
				return 0;
			}
			mapped = m;
		}
		else
		{
			if (address >= mSize) return 0;
		}

		uint32 word = HiddenNibble(mapped & ~3U);
		switch (size)
		{
		case Sz.Byte: return word >> (24 - 8 * (int)(mapped & 3)) & 0xff;
		case Sz.Half: return word >> (16 - 8 * (int)(mapped & 2)) & 0xffff;
		case Sz.Word: return word;
		default: return (uint64)HiddenNibble(mapped + 0) << 32 | HiddenNibble(mapped + 4);
		}
	}

	// RDRAM::Writable::write<Size>(address, value, device)
	public void Write(int size, uint32 address, uint64 value, RBusDevice device)
	{
		var address;
		if (!mMapIdentity)
		{
			uint32 mapped;
			if (!Translate(address, out mapped))
			{
				if (IsHwDevice(device)) mSys.mRi.AckError();
				return;
			}
			address = mapped;
		}
		else
		{
			if (address >= mSize) return;
		}
		RawWrite(size, address, value);
		HiddenUpdate(size, address, value);
	}

	public void EbusWrite(int size, uint32 address, uint64 value)
	{
		var address;
		if (!mMapIdentity)
		{
			uint32 mapped;
			if (!Translate(address, out mapped))
			{
				mSys.mRi.AckError();
				return;
			}
			address = mapped;
		}
		else
		{
			if (address >= mSize) return;
		}
		RawWrite(size, address, value);
		HiddenEbusScatter(size, address, value);
	}

	public void WriteBurst(int kind, uint32 address, uint32* value, RBusDevice device)
	{
		var address;
		if (!mMapIdentity)
		{
			uint32 mapped;
			if (!Translate(address, out mapped))
			{
				if (IsHwDevice(device)) mSys.mRi.AckError();
				return;
			}
			address = mapped;
		}
		else
		{
			if (address >= mSize) return;
		}
		RawSetWord(address | 0x00, value[0]);
		RawSetWord(address | 0x04, value[1]);
		RawSetWord(address | 0x08, value[2]);
		RawSetWord(address | 0x0c, value[3]);
		if (kind == Sz.ICache)
		{
			RawSetWord(address | 0x10, value[4]);
			RawSetWord(address | 0x14, value[5]);
			RawSetWord(address | 0x18, value[6]);
			RawSetWord(address | 0x1c, value[7]);
		}
		HiddenUpdateWords4(address, value);
		if (kind == Sz.ICache) HiddenUpdateWords4(address + 16, value + 4);
	}

	public void ReadBurst(int kind, uint32 address, uint32* value, RBusDevice device)
	{
		let count = kind == Sz.ICache ? 8 : 4;
		if (!mMapIdentity)
		{
			uint32 mapped;
			if (!Translate(address, out mapped))
			{
				if (IsHwDevice(device)) mSys.mRi.AckError();
				for (int i < count) value[i] = 0;
				return;
			}
			uint32 chipIndex = mapped / (2 * 1024 * 1024);
			for (int i < count) value[i] = (uint32)Degrade(mapped | (uint32)(i * 4), RawWord(mapped | (uint32)(i * 4)), chipIndex);
			return;
		}
		if (address >= mSize)
		{
			for (int i < count) value[i] = 0;
			return;
		}
		for (int i < count) value[i] = RawWord(address | (uint32)(i * 4));
	}

	// ---- RAMBUS register file (rdram.cpp, io.cpp) ----
	static uint16 DecodeDeviceID(uint32 value)
	{
		return (uint16)((value >> 26 & 0x3f)
			| (value >> 23 & 1) << 6
			| (value >> 8 & 0xff) << 7
			| (value >> 7 & 1) << 15);
	}

	static uint8 DecodeCCI(uint32 mode)
	{
		uint32 cci = 0;
		cci |= (mode >> 6 & 1) << 0;
		cci |= (mode >> 14 & 1) << 1;
		cci |= (mode >> 22 & 1) << 2;
		cci |= (mode >> 7 & 1) << 3;
		cci |= (mode >> 15 & 1) << 4;
		cci |= (mode >> 23 & 1) << 5;
		return (uint8)(cci ^ 0x3f);
	}

	static uint32 EncodeCCI(uint8 cciIn)
	{
		uint32 cci = (uint32)(cciIn ^ 0x3f) & 0x3f;
		uint32 value = 0;
		value |= (cci >> 0 & 1) << 6;
		value |= (cci >> 1 & 1) << 14;
		value |= (cci >> 2 & 1) << 22;
		value |= (cci >> 3 & 1) << 7;
		value |= (cci >> 4 & 1) << 15;
		value |= (cci >> 5 & 1) << 23;
		return value;
	}

	void UpdateMapping()
	{
		mMapIdentity = true;
		for (uint32 n < 4)
		{
			let chip = ref mChips[n];
			if (!chip.present) continue;
			if (!chip.enable || chip.deviceID != n * 2 || chip.cci < chip.ccHigh)
			{
				mMapIdentity = false;
				return;
			}
		}
	}

	// returns the chip index or -1
	int SelectChip(uint32 select, bool broadcast)
	{
		if (broadcast) return -1;
		if (!mSys.mRi.Active) return -1;

		bool seenDisabled = false;
		for (int n < 4)
		{
			let chip = ref mChips[n];
			if (!chip.present) continue;
			bool match = ((uint32)chip.deviceID & ~1U) == (select & ~1U);
			if (chip.enable)
			{
				if (match) return n;
			}
			else if (!seenDisabled)
			{
				seenDisabled = true;
				if (match) return n;
			}
		}
		return -1;
	}

	uint32 ReadRegister(ref Chip chip, uint32 index)
	{
		if (!chip.enable) return 0;
		if (index >= 10) return 0;

		uint32 data = 0;
		if (index == 0) data = chip.deviceType;
		if (index == 1) data = chip.deviceIDReg;
		if (index == 2)
		{
			data = chip.delay;
			data |= 3 << 24;
			data |= 3 << 16;
			data |= 2 << 8;
			data |= 3 << 0;
		}
		if (index == 3)
		{
			data = chip.mode & ~0x00c0c0c0U;
			uint8 cci = chip.autoCurrent ? chip.ccInternal : DecodeCCI(chip.mode);
			data |= EncodeCCI(cci);
			data ^= 0xc0c0'c0c0;
		}
		if (index == 4) data = chip.refreshInterval;
		if (index == 5) data = chip.refreshRow;
		if (index == 6) data = chip.rasInterval;
		if (index == 7) data = chip.minInterval;
		if (index == 8) data = chip.addressSelect;
		if (index == 9) data = chip.deviceManufacturer;
		return data;
	}

	void WriteRegister(ref Chip chip, uint32 index, uint32 dataIn, uint8 repeatLength)
	{
		var data = dataIn;
		if (index >= 10) return;

		if (chip.writeDelay != 1)
		{
			if (repeatLength >= 16)
				data = data << 16 | data >> 16;
			else
				return;
		}

		if (index == 0) return;
		if (index == 1)
		{
			chip.deviceIDReg = data;
			chip.deviceID = DecodeDeviceID(data);
		}
		if (index == 2)
		{
			chip.delay = data & 0x3838'1838;
			chip.writeDelay = (uint8)(chip.delay >> 3 & 7);
		}
		if (index == 3)
		{
			chip.mode = data;
			chip.enable = (data >> 25 & 1) != 0;
			chip.autoCurrent = (data >> 31 & 1) != 0;
			chip.cci = DecodeCCI(data);
			if (chip.autoCurrent) chip.ccInternal = chip.cci;
		}
		if (index == 4) chip.refreshInterval = data;
		if (index == 5) chip.refreshRow = data;
		if (index == 6) chip.rasInterval = data;
		if (index == 7) chip.minInterval = data;
		if (index == 8) chip.addressSelect = data;
		if (index == 9) return;

		UpdateMapping();
	}

	// RDRAM::readWord (io.cpp): register space 0x03f00000.. (address is the physical address)
	public uint32 ReadWord(uint32 address)
	{
		bool broadcast = (address >> 19 & 1) != 0;
		uint32 select = address >> 10 & 0x1ff;
		uint32 offset = address & 0x3ff;

		if (broadcast || !mSys.mRi.Active) return 0;

		if (offset >= 0x200)
		{
			int c = SelectChip(select, false);
			return c >= 0 ? mChips[c].row : 0;
		}

		uint32 index = (offset >> 2) & 15;
		int chip = SelectChip(select, false);
		if (chip < 0) return 0;
		return ReadRegister(ref mChips[chip], index);
	}

	public void WriteWord(uint32 address, uint32 data, uint8 repeatLength)
	{
		bool broadcast = (address >> 19 & 1) != 0;
		uint32 select = address >> 10 & 0x1ff;
		uint32 offset = address & 0x3ff;

		if (!mSys.mRi.Active) return;

		if (offset >= 0x200)
		{
			if (broadcast)
			{
				for (uint32 n < 4) if (mChips[n].present) mChips[n].row = data;
			}
			else
			{
				int c = SelectChip(select, false);
				if (c >= 0) mChips[c].row = data;
			}
			return;
		}

		uint32 index = (offset >> 2) & 15;

		if (broadcast)
		{
			for (uint32 n < 4)
			{
				if (!mChips[n].present) continue;
				WriteRegister(ref mChips[n], index, data, repeatLength);
			}
			return;
		}

		int chip = SelectChip(select, false);
		if (chip < 0) return;
		WriteRegister(ref mChips[chip], index, data, repeatLength);
	}
}
