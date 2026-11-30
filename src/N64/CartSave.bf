// Copyright (c) 2004-2025 ares team, Near et al.
// Licensed under the ISC license; see ../../LICENSE-ares.txt.
// Port of ares/n64/cartridge: RamDevice (SRAM) and Flash (flash.cpp). Storage is kept as raw big-endian bytes,
// which is also the on-disk format of the save files.
using System;

namespace BeefEmu.N64;

class CartSram : IPiDevice
{
	public uint8* mData;
	public uint32 mSize;
	uint8* mView;
	uint32 mViewSize;
	uint32 mViewOffset;

	public this(uint32 size)
	{
		mSize = size;
		mData = (uint8*)Internal.StdMalloc(size);
		Internal.MemSet(mData, 0xff, size);
	}

	public ~this() { Internal.StdFree(mData); }

	public bool PiAddress(uint32 address, PiTiming timing)
	{
		if (address < 0x0800'0000 || address > 0x0fff'ffff) return false;
		uint32 offset = address - 0x0800'0000;
		if (mSize > 32768)
		{
			uint32 bank = offset >> 18;
			if (bank >= mSize >> 15) return false;
			if ((offset & 0x3ffff) >= 0x8000) return false;
			mView = mData + (bank << 15);
			mViewSize = 0x8000;
			mViewOffset = offset & 0x7fff;
		}
		else
		{
			// maskByte: the SRAM size is a power of two
			mView = mData;
			mViewSize = mSize;
			mViewOffset = offset & (mSize - 1);
		}
		return true;
	}

	public int32 PiReadHalf(PiTiming timing)
	{
		if (mViewOffset + 1 >= mViewSize) return -1;
		uint16 data = (uint16)((uint32)mView[mViewOffset] << 8 | mView[mViewOffset + 1]);
		mViewOffset += 2;
		return data;
	}

	public void PiWriteHalf(uint16 data, PiTiming timing)
	{
		if (mViewOffset + 1 >= mViewSize) return;
		mView[mViewOffset] = (uint8)(data >> 8);
		mView[mViewOffset + 1] = (uint8)data;
		mViewOffset += 2;
	}
}

class CartFlash : IPiDevice
{
	const uint32 FlashMs = 187500;

	struct Model
	{
		public uint16 manufacturerId, deviceId;
		public bool wordIndexed;
		public uint32 sectorEraseClocks, chipEraseClocks, programClocks;
		public this(uint16 m, uint16 d, bool w, uint32 se, uint32 ce, uint32 pc)
		{
			manufacturerId = m; deviceId = d; wordIndexed = w; sectorEraseClocks = se; chipEraseClocks = ce; programClocks = pc;
		}
	}

	// MX29L1100 and MX29L1101_A (the default model)
	static Model sMx29l1100 = .(0x00c2, 0x001e, true, 85 * FlashMs, 85 * FlashMs, (3500 * FlashMs) / 1000);
	static Model sDefault = .(0x00c2, 0x001d, false, 85 * FlashMs, 85 * FlashMs, (3500 * FlashMs) / 1000);

	enum Mode { ReadArray, Status, SiliconID, LoadBytePage }
	enum EraseSetup { None, Chip, Sector }
	enum Busy { None, Erase, Program }

	N64System mSys;
	public uint8* mData;
	public uint32 mSize;
	Model mModel;
	Mode mMode;
	uint8 mStatus;
	EraseSetup mEraseSetup;
	uint32 mEraseSector;
	Busy mBusy;
	uint8[128] mPageBuffer;
	uint32 mPiOffset;
	bool mCirHighValid;
	uint16 mCirHigh;
	bool mOpenBus;
	bool mStatusStale;
	uint16 mStatusStaleValue;
	uint8 mPendingModeCmd;
	uint8 mPendingModeCount;
	uint32 mBurstIndex;

	public this(N64System sys, uint32 size, bool mx29l1100)
	{
		mSys = sys;
		mSize = size;
		mData = (uint8*)Internal.StdMalloc(size);
		Internal.MemSet(mData, 0xff, size);
		mModel = mx29l1100 ? sMx29l1100 : sDefault;
	}

	public ~this() { Internal.StdFree(mData); }

	bool Macronix => mModel.manufacturerId == 0x00c2;
	bool Matsushita => mModel.manufacturerId == 0x0032;

	void SetStatusBits(uint8 mask, bool on) { if (on) mStatus |= mask; else mStatus &= ~mask; }

	public void Power()
	{
		mSys.mQueue.Remove(QueueEvent.Flash_Complete);
		mMode = .ReadArray;
		mStatus = 0;
		mStatus |= 0x80; // wsmReady
		if (Macronix) mStatus = (mStatus & ~0x0cU) | 0x0c; // ok() = 3
		mEraseSetup = .None;
		mEraseSector = 0;
		mBusy = .None;
		for (int i < 128) mPageBuffer[i] = 0xff;
		mPiOffset = 0;
		mCirHighValid = false;
		mCirHigh = 0;
		mOpenBus = false;
		mStatusStale = false;
		mStatusStaleValue = 0;
		mPendingModeCmd = 0;
		mPendingModeCount = 0;
		mBurstIndex = 0;
	}

	uint32 ArrayOffset(uint32 flashOffset) => mModel.wordIndexed ? flashOffset << 1 : flashOffset;
	uint32 WrapMask => mModel.wordIndexed ? 0x3fffU : 0x7fffU;

	uint16 SiliconHalf(uint32 halfIndex)
	{
		uint16[4] id = .(0x1111, 0x8001, mModel.manufacturerId, mModel.deviceId);
		if (halfIndex < 4) return id[halfIndex];
		if (Matsushita) return id[3];
		return id[halfIndex & 3];
	}

	public bool PiAddress(uint32 address, PiTiming timing)
	{
		if (address < 0x0800'0000 || address > 0x0fff'ffff) return false;
		mPiOffset = address - 0x0800'0000;
		mCirHighValid = false;
		mBurstIndex = 0;
		return true;
	}

	public int32 PiReadHalf(PiTiming timing)
	{
		if (mOpenBus) return -1;

		if (mMode == .Status)
		{
			if ((mPiOffset & 0x2'0000) != 0)
			{
				mOpenBus = true;
				return -1;
			}
			if (mStatusStale)
			{
				mStatusStale = false;
				uint16 stale = mStatusStaleValue;
				mPiOffset += 2;
				mBurstIndex++;
				return stale;
			}
			uint16 d = mStatus;
			mStatusStaleValue = d;
			mPiOffset += 2;
			mBurstIndex++;
			return d;
		}

		if (mMode == .SiliconID)
		{
			if ((mPiOffset & 0x2'0000) != 0 && Matsushita)
			{
				mOpenBus = true;
				return -1;
			}
			uint16 d = SiliconHalf(mBurstIndex);
			mStatusStaleValue = d;
			mPiOffset += 2;
			mBurstIndex++;
			return d;
		}

		if (mMode == .LoadBytePage)
		{
			uint32 index = (mPiOffset & 0x7f) & ~1U;
			uint16 d = (uint16)((uint32)mPageBuffer[index] << 8 | mPageBuffer[index + 1]);
			mStatusStaleValue = d;
			mPiOffset += 2;
			return d;
		}

		uint32 mask = WrapMask;
		uint32 offset = ArrayOffset(mPiOffset);
		uint16 data = 0;
		if (offset + 1 < mSize) data = (uint16)((uint32)mData[offset] << 8 | mData[offset + 1]);
		mStatusStaleValue = data;
		if (mModel.wordIndexed) mPiOffset = (mPiOffset & ~mask) | ((mPiOffset + 1) & mask);
		else mPiOffset = (mPiOffset & ~mask) | ((mPiOffset + 2) & mask);
		return data;
	}

	public void PiWriteHalf(uint16 data, PiTiming timing)
	{
		uint32 offset = mPiOffset & ~1U;

		if (offset == 0x1'0000 || offset == 0x1'0002)
		{
			if (!mCirHighValid)
			{
				mCirHigh = data;
				mCirHighValid = true;
				mPiOffset += 2;
				return;
			}
			mCirHighValid = false;
			mPiOffset += 2;
			Command((uint32)mCirHigh << 16 | data);
			return;
		}

		if (mMode == .Status)
		{
			if (Matsushita) mStatus &= ~0x0cU;
			else if (Macronix && offset == 0 && data == 0) mStatus |= 0x0c;
			mPiOffset += 2;
			return;
		}

		if (mMode == .LoadBytePage)
		{
			uint32 index = offset & 0x7f;
			if (Matsushita)
			{
				mPageBuffer[index] &= (uint8)(data >> 8);
				mPageBuffer[index + 1] &= (uint8)data;
			}
			else
			{
				mPageBuffer[index] = (uint8)(data >> 8);
				mPageBuffer[index + 1] = (uint8)data;
			}
			mPiOffset += 2;
			return;
		}

		mPiOffset += 2;
	}

	void Command(uint32 data)
	{
		uint8 cmd = (uint8)(data >> 24);
		mOpenBus = false;

		if (mBusy != .None) return;

		if (Macronix && cmd == 0xd2)
		{
			if (mPendingModeCmd != cmd)
			{
				mPendingModeCmd = cmd;
				mPendingModeCount = 1;
				return;
			}
			mPendingModeCount++;
			if (mPendingModeCount < 2) return;
		}
		mPendingModeCmd = 0;
		mPendingModeCount = 0;

		switch (cmd)
		{
		case 0x3c: // ChipEraseSetup
			mEraseSetup = .Chip;
		case 0x4b: // SectorEraseSetup
			mEraseSetup = .Sector;
			mEraseSector = (data & 0x3ff) >> 7;
		case 0x78: // Erase
			if (mEraseSetup == .None) return;
			uint32 duration = mModel.sectorEraseClocks;
			if (mEraseSetup == .Chip)
			{
				duration = mModel.chipEraseClocks;
				Internal.MemSet(mData, 0xff, mSize);
			}
			if (mEraseSetup == .Sector)
			{
				uint32 b = mEraseSector << 14;
				if (b + 0x4000 <= mSize) Internal.MemSet(mData + b, 0xff, 0x4000);
			}
			mEraseSetup = .None;
			mMode = .Status;
			mStatus &= ~0x80U; // wsmReady = 0
			SetStatusBits(0x02, true); // eraseBusy
			mStatusStale = Macronix;
			mBusy = .Erase;
			mSys.mQueue.Insert(QueueEvent.Flash_Complete, duration);
		case 0xa5: // ProgramPage
			uint32 page = data & 0x3ff;
			uint32 b = page << 7;
			for (uint32 index = 0; index < 128; index++)
			{
				if (b + index < mSize) mData[b + index] &= mPageBuffer[index];
			}
			for (int i < 128) mPageBuffer[i] = 0xff;
			mMode = .Status;
			mStatus &= ~0x80U;
			SetStatusBits(0x01, true); // programBusy
			mStatusStale = Macronix;
			mBusy = .Program;
			mSys.mQueue.Insert(QueueEvent.Flash_Complete, mModel.programClocks);
		case 0xb4: // LoadBytePage
			mMode = .LoadBytePage;
		case 0xd2: // Status
			mMode = .Status;
			mStatusStale = Macronix;
		case 0xe1: // SiliconID
			mMode = .SiliconID;
		case 0xf0: // ReadArray
			mMode = .ReadArray;
		default:
		}
	}

	public void Finish()
	{
		mStatus |= 0x80;
		mStatus &= ~0x03U; // busy = 0
		if (mBusy == .Erase && Matsushita) mStatus |= 0x08;
		if (mBusy == .Program && Matsushita) mStatus |= 0x04;
		mBusy = .None;
	}
}
