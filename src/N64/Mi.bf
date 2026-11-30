// Copyright (c) 2004-2025 ares team, Near et al.
// Licensed under the ISC license; see ../../LICENSE-ares.txt.
// Port of ares/n64/mi (mi.cpp, io.cpp, bus.hpp): MIPS Interface, interrupt controller and the
// RDRAM read/write dispatch (repeat mode, ebus test mode, RDRAM register space).
using System;

namespace BeefEmu.N64;

enum MiIrq : int
{
	SP, SI, AI, VI, PI, DP
}

class Mi
{
	N64System mSys;

	// ares: struct Interrupt { b1 line = 1; b1 mask; }
	bool[6] mLine;
	bool[6] mMask;

	uint32 mRepeatLength; // n7
	bool mRepeatMode;
	bool mEbusTestMode;
	bool mRdramRegisterSelect;

	const uint32 RevisionIo = 0x02, RevisionRac = 0x01, RevisionRdp = 0x02, RevisionRsp = 0x02;

	public this(N64System sys)
	{
		mSys = sys;
		Power();
	}

	public void Power()
	{
		for (int i < 6) { mLine[i] = true; mMask[i] = false; }
		mRepeatLength = 0;
		mRepeatMode = false;
		mEbusTestMode = false;
		mRdramRegisterSelect = false;
	}

	public bool EbusTestMode => mEbusTestMode;

	public void Raise(MiIrq source)
	{
		mLine[(int)source] = true;
		Poll();
	}

	public void Lower(MiIrq source)
	{
		mLine[(int)source] = false;
		Poll();
	}

	public void Poll()
	{
		bool line = false;
		for (int i < 6) line |= mLine[i] & mMask[i];
		mSys.mCpu.SetInterruptPending(2, line); // CPU::Interrupt::RCP
	}

	// MI_INTR value, used by diagnostics
	public uint32 IntrBits()
	{
		uint32 d = 0;
		for (int i < 6) if (mLine[i]) d |= 1U << i;
		return d;
	}

	public uint32 MaskBits()
	{
		uint32 d = 0;
		for (int i < 6) if (mMask[i]) d |= 1U << i;
		return d;
	}

	// io.cpp
	public uint32 ReadWord(uint32 address)
	{
		let index = (address & 0xf) >> 2;
		uint32 data = 0;

		if (index == 0)
		{
			// MI_MODE
			data = mRepeatLength & 0x7f;
			if (mRepeatMode) data |= 1 << 7;
			if (mEbusTestMode) data |= 1 << 8;
			if (mRdramRegisterSelect) data |= 1 << 9;
		}
		if (index == 1)
		{
			// MI_VERSION
			data = RevisionIo | RevisionRac << 8 | RevisionRdp << 16 | RevisionRsp << 24;
		}
		if (index == 2) data = IntrBits();  // MI_INTR
		if (index == 3) data = MaskBits();  // MI_INTR_MASK
		return data;
	}

	public void WriteWord(uint32 address, uint32 data)
	{
		let index = (address & 0xf) >> 2;

		if (index == 0)
		{
			// MI_MODE
			mRepeatLength = data & 0x7f;
			if ((data & (1 << 7)) != 0) mRepeatMode = false;
			if ((data & (1 << 8)) != 0) mRepeatMode = true;
			if ((data & (1 << 9)) != 0) mEbusTestMode = false;
			if ((data & (1 << 10)) != 0) mEbusTestMode = true;
			if ((data & (1 << 11)) != 0) Lower(.DP);
			if ((data & (1 << 12)) != 0) mRdramRegisterSelect = false;
			if ((data & (1 << 13)) != 0) mRdramRegisterSelect = true;
		}

		if (index == 3)
		{
			// MI_INTR_MASK
			for (int i < 6)
			{
				if ((data & (1U << (i * 2))) != 0) mMask[i] = false;
				if ((data & (2U << (i * 2))) != 0) mMask[i] = true;
			}
			Poll();
		}
	}

	// ---- bus.hpp ----
	// MI::readRdram<Size>
	public uint64 ReadRdram(int size, uint32 address, RBusDevice device)
	{
		if (address <= 0x03ef'ffff)
		{
			if (mEbusTestMode && device == .VR4300_UNCACHED)
				return mSys.mRdram.EbusRead(size, address);
			return mSys.mRdram.Read(size, address, device);
		}

		uint64 data = RdramRegRead(size, address);
		if (device == .VR4300_UNCACHED && !mRdramRegisterSelect && (address & 4) != 0) data = 0;
		return data;
	}

	// RDRAM is a Memory::RCP<RDRAM>: read<Size> takes DefaultReadCycles*2 clocks and extracts from the word
	uint64 RdramRegRead(int size, uint32 address)
	{
		mSys.mCpu.Step(40);
		uint32 word = mSys.mRdram.ReadWord(address);
		switch (size)
		{
		case Sz.Byte: return (word >> (24 - 8 * (int)(address & 3))) & 0xff;
		case Sz.Half: return (word >> (16 - 8 * (int)(address & 2))) & 0xffff;
		case Sz.Word: return word;
		default: return (uint64)word << 32 | mSys.mRdram.ReadWord(address + 4);
		}
	}

	// RCP<T>::write<Size> as seen by RDRAM::writeWord (the CPU write queue is not emulated: 0 cycles)
	void RdramRegWrite(int size, uint32 address, uint64 value, uint8 repeatLength)
	{
		uint32 word;
		switch (size)
		{
		case Sz.Byte: word = (uint32)(value << (24 - 8 * (int)(address & 3)));
		case Sz.Half: word = (uint32)(value << (16 - 8 * (int)(address & 2)));
		case Sz.Word: word = (uint32)value;
		default: word = (uint32)(value >> 32);
		}
		mSys.mRdram.WriteWord(address, word, repeatLength);
	}

	void WriteRdramRepeat(int size, uint32 addressIn, uint64 valueIn)
	{
		var address = addressIn;
		var value = valueIn;
		uint32 length = mRepeatLength + 1;

		if (size == Sz.Byte)
		{
			value = value & (0xFFFFFFFFUL >> (24 - (int)(address & 3) * 8));
			value = (uint32)((value << 24) | (value >> 8));
		}
		else if (size == Sz.Half)
		{
			value = value & (0xFFFFFFFFUL >> (16 - (int)(address & 2) * 8));
			value = (uint32)((value << 16) | (value >> 16));
		}
		if (size != Sz.Dual)
			value = (value << 32) | (uint32)value;

		uint32 end = Math.Min((address & ~7U) + length, mSys.mRdram.mSize);
		if (end <= address) return;
		length = end - address;

		let ram = mSys.mRdram;
		if ((address & 1) != 0)
		{
			ram.Write(Sz.Byte, address, value >> 56, .VR4300_UNCACHED);
			value = (value << 8) | (value >> 56);
			address = (address & ~0x7FFU) | ((address + 1) & 0x7FF);
			length -= 1;
		}
		if ((address & 2) != 0 && length >= 2)
		{
			ram.Write(Sz.Half, address, value >> 48, .VR4300_UNCACHED);
			value = (value << 16) | (value >> 48);
			address = (address & ~0x7FFU) | ((address + 2) & 0x7FF);
			length -= 2;
		}
		if ((address & 4) != 0 && length >= 4)
		{
			ram.Write(Sz.Word, address, value >> 32, .VR4300_UNCACHED);
			value = (value << 32) | (value >> 32);
			address = (address & ~0x7FFU) | ((address + 4) & 0x7FF);
			length -= 4;
		}

		while (length >= 8)
		{
			ram.Write(Sz.Dual, address, value, .VR4300_UNCACHED);
			address = (address & ~0x7FFU) | ((address + 8) & 0x7FF);
			length -= 8;
		}
		if (length >= 4)
		{
			ram.Write(Sz.Word, address, value >> 32, .VR4300_UNCACHED);
			value <<= 32;
			address += 4;
			length -= 4;
		}
		if (length >= 2)
		{
			ram.Write(Sz.Half, address, value >> 48, .VR4300_UNCACHED);
			value <<= 16;
			address += 2;
			length -= 2;
		}
		if (length == 1)
			ram.Write(Sz.Byte, address, value >> 56, .VR4300_UNCACHED);
	}

	// MI::writeRdram<Size>
	public void WriteRdram(int size, uint32 address, uint64 value, RBusDevice device)
	{
		bool rep = false;
		if (device == .VR4300_UNCACHED && mRepeatMode)
		{
			mRepeatMode = false;
			rep = true;
		}

		if (address <= 0x03ef'ffff)
		{
			if (rep) { WriteRdramRepeat(size, address, value); return; }
			if (mEbusTestMode && device == .VR4300_UNCACHED)
			{
				mSys.mRdram.EbusWrite(size, address, value);
				return;
			}
			mSys.mRdram.Write(size, address, value, device);
			return;
		}

		if (rep)
		{
			uint32 word = (uint32)value;
			if (size == Sz.Byte) word = (uint32)value << (24 - 8 * (int)(address & 3));
			if (size == Sz.Half) word = (uint32)value << (16 - 8 * (int)(address & 2));
			if (size == Sz.Dual) word = (uint32)(value >> 32);
			mSys.mRdram.WriteWord(address, word, (uint8)(mRepeatLength + 1));
			return;
		}
		RdramRegWrite(size, address, value, 0);
	}

	// MI::readRdramBurst / writeRdramBurst. Returns false when the CPU got frozen (ebus mode).
	public void ReadRdramBurst(int kind, uint32 address, uint32* data, RBusDevice device)
	{
		if (mEbusTestMode) { EbusFreeze(); return; }

		if (address <= 0x03ef'ffff)
		{
			mSys.mRdram.ReadBurst(kind, address, data, device);
			return;
		}

		data[0] = mSys.mRdram.ReadWord(address | 0x0);
		data[1] = 0;
		data[2] = 0;
		data[3] = 0;
		if (kind == Sz.ICache)
		{
			data[4] = 0;
			data[5] = 0;
			data[6] = 0;
			data[7] = 0;
		}
	}

	public void WriteRdramBurst(int kind, uint32 address, uint32* data, RBusDevice device)
	{
		if (mEbusTestMode) { EbusFreeze(); return; }

		if (address <= 0x03ef'ffff)
		{
			mSys.mRdram.WriteBurst(kind, address, data, device);
			return;
		}

		mSys.mRdram.WriteWord(address | 0x0, data[0], 0);
	}

	void EbusFreeze()
	{
		mSys.Unusual("[MI] cached RDRAM access while ebus mode is enabled; console hangs");
		mSys.mCpu.SetSysadFrozen(true);
	}
}
