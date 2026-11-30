// Copyright (c) 2004-2025 ares team, Near et al.
// Licensed under the ISC license; see ../../LICENSE-ares.txt.
// Port of ares/sfc/memory: Bus, ReadableMemory, WritableMemory.
using System;
using System.Collections;

namespace BeefEmu.SFC;

typealias BusRead = delegate uint8(uint32 address, uint8 data);
typealias BusWrite = delegate void(uint32 address, uint8 data);

class SfcMemory
{
	public uint8* mData;
	public uint32 mSize;
	public bool mWritable = true; // WritableMemory (RAM) vs ReadableMemory (ROM)

	public ~this() { Reset(); }

	public void Reset()
	{
		if (mData != null) delete mData;
		mData = null;
		mSize = 0;
	}

	public void Allocate(uint32 size, uint8 fill = 0xff)
	{
		Reset();
		mData = new uint8[size]*;
		mSize = size;
		for (uint32 i < size) mData[i] = fill;
	}

	public uint8 Read(uint32 address, uint8 data) => mData[address];

	public void Write(uint32 address, uint8 data)
	{
		if (mWritable) mData[address] = data;
	}
}

class Bus
{
	uint8* mLookup;
	uint32* mTarget;

	BusRead[256] mReader;
	BusWrite[256] mWriter;
	uint32[256] mCounter;

	Sfc mSys;

	public this(Sfc sys) { mSys = sys; }

	public ~this()
	{
		if (mLookup != null) delete mLookup;
		if (mTarget != null) delete mTarget;
		for (int i < 256) { delete mReader[i]; delete mWriter[i]; }
	}

	public static uint32 Mirror(uint32 addressIn, uint32 sizeIn)
	{
		var address = addressIn;
		var size = sizeIn;
		if (size == 0) return 0;
		uint32 base_ = 0;
		uint32 mask = 1 << 23;
		while (address >= size)
		{
			while ((address & mask) == 0) mask >>= 1;
			address -= mask;
			if (size > mask)
			{
				size -= mask;
				base_ += mask;
			}
			mask >>= 1;
		}
		return base_ + address;
	}

	public static uint32 Reduce(uint32 addressIn, uint32 maskIn)
	{
		var address = addressIn;
		var mask = maskIn;
		while (mask != 0)
		{
			uint32 bits = (mask & (0 - mask)) - 1;
			address = ((address >> 1) & ~bits) | (address & bits);
			mask = (mask & (mask - 1)) >> 1;
		}
		return address;
	}

	public void Reset()
	{
		for (int id < 256)
		{
			delete mReader[id]; mReader[id] = null;
			delete mWriter[id]; mWriter[id] = null;
			mCounter[id] = 0;
		}

		if (mLookup != null) delete mLookup;
		if (mTarget != null) delete mTarget;

		mLookup = new uint8[16 * 1024 * 1024]*;
		mTarget = new uint32[16 * 1024 * 1024]*;

		mReader[0] = new (a, d) => d;
		mWriter[0] = new (a, d) => { };

		mSys.mCpu.Map();
		mSys.mPpu.Map();
	}

	static uint32 Hex(StringView s)
	{
		uint32 v = 0;
		for (let c in s)
		{
			uint32 d = 0;
			if (c >= '0' && c <= '9') d = (uint32)(c - '0');
			else if (c >= 'a' && c <= 'f') d = (uint32)(c - 'a') + 10;
			else if (c >= 'A' && c <= 'F') d = (uint32)(c - 'A') + 10;
			else continue;
			v = v * 16 + d;
		}
		return v;
	}

	static void ParseRange(StringView s, out uint32 lo, out uint32 hi)
	{
		let idx = s.IndexOf('-');
		if (idx >= 0) { lo = Hex(s.Substring(0, idx)); hi = Hex(s.Substring(idx + 1)); }
		else { lo = Hex(s); hi = lo; }
	}

	// address format: "00-3f,80-bf:8000-ffff,..." (banks ':' addresses)
	public uint32 Map(BusRead read, BusWrite write, StringView addr, uint32 sizeIn = 0, uint32 baseIn = 0, uint32 mask = 0)
	{
		uint32 id = 1;
		while (mCounter[id] != 0)
		{
			if (++id >= 256) { Console.WriteLine("SFC error: bus map exhausted"); return 0; }
		}

		mReader[id] = read;
		mWriter[id] = write;

		let colon = addr.IndexOf(':');
		var banks = addr.Substring(0, colon);
		var addrs = addr.Substring(colon + 1);
		uint32 size = sizeIn;
		uint32 base_ = baseIn;

		for (let bank in banks.Split(','))
		{
			for (let a in addrs.Split(','))
			{
				uint32 bankLo, bankHi, addrLo, addrHi;
				ParseRange(bank, out bankLo, out bankHi);
				ParseRange(a, out addrLo, out addrHi);

				for (uint32 b = bankLo; b <= bankHi; b++)
				{
					for (uint32 ad = addrLo; ad <= addrHi; ad++)
					{
						uint32 key = (b << 16) | ad;
						uint32 pid = mLookup[key];
						if (pid != 0 && --mCounter[pid] == 0)
						{
							delete mReader[pid]; mReader[pid] = null;
							delete mWriter[pid]; mWriter[pid] = null;
						}

						uint32 offset = Reduce(key, mask);
						if (size != 0) base_ = Mirror(base_, size);
						if (size != 0) offset = base_ + Mirror(offset, (uint32)(size - base_));
						mLookup[key] = (uint8)id;
						mTarget[key] = offset;
						mCounter[id]++;
					}
				}
			}
		}

		return id;
	}

	[Inline] public uint8 Read(uint32 addressIn, uint8 data)
	{
		var address = addressIn & 0xffffff;
		if ((address & 0x40e000) == 0) address = 0x7e0000 | (address & 0x1fff); // de-mirror WRAM
		return mReader[mLookup[address]](mTarget[address], data);
	}

	[Inline] public void Write(uint32 addressIn, uint8 data)
	{
		let address = addressIn & 0xffffff;
		mWriter[mLookup[address]](mTarget[address], data);
	}
}
