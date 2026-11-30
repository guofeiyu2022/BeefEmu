// Copyright (c) 2004-2025 ares team, Near et al.
// Licensed under the ISC license; see ../../LICENSE-ares.txt.
// Port of ares/ps1/memory: memory interface, Readable/Writable memory, MemoryControl (0x1f801000..) and the system Bus.
using System;

namespace BeefEmu.PS1;

static class Sz
{
	public const int Byte = 1;
	public const int Half = 2;
	public const int Word = 4;
}

// ares: Memory::Interface (readByte/readHalf/readWord/writeByte/writeHalf/writeWord + cycle variants)
interface IMem
{
	uint32 ReadByte(uint32 address);
	uint32 ReadHalf(uint32 address);
	uint32 ReadWord(uint32 address);
	void WriteByte(uint32 address, uint32 data);
	void WriteHalf(uint32 address, uint32 data);
	void WriteWord(uint32 address, uint32 data);
	// readCycle/writeCycle: default dispatches on size
	uint32 ReadCycle(uint32 address, int size);
	void WriteCycle(uint32 address, uint32 data, int size, uint32 byteEnable);
}

abstract class MemDevice : IMem
{
	public abstract uint32 ReadByte(uint32 address);
	public abstract uint32 ReadHalf(uint32 address);
	public abstract uint32 ReadWord(uint32 address);
	public abstract void WriteByte(uint32 address, uint32 data);
	public abstract void WriteHalf(uint32 address, uint32 data);
	public abstract void WriteWord(uint32 address, uint32 data);

	public virtual uint32 ReadCycle(uint32 address, int size)
	{
		if (size == Sz.Byte) return ReadByte(address);
		if (size == Sz.Half) return ReadHalf(address);
		return ReadWord(address);
	}

	public virtual void WriteCycle(uint32 address, uint32 data, int size, uint32 byteEnable)
	{
		if (size == Sz.Byte) WriteByte(address, data);
		else if (size == Sz.Half) WriteHalf(address, data);
		else WriteWord(address, data);
	}
}

// Memory::Readable (BIOS) and Memory::Writable (RAM, scratchpad, VRAM)
class RamBlock : MemDevice
{
	public uint8* mData;
	public uint32 mSize;
	public uint32 mMaskByte, mMaskHalf, mMaskWord;
	public bool mWritable = true;

	public ~this() { Reset(); }

	public void Reset()
	{
		if (mData != null) delete mData;
		mData = null;
		mSize = 0;
		mMaskByte = 0; mMaskHalf = 0; mMaskWord = 0;
	}

	static uint32 RoundPow2(uint32 v)
	{
		uint32 r = 1;
		while (r < v) r <<= 1;
		return r;
	}

	public void Allocate(uint32 capacity, uint32 fillWith = 0xffffffff)
	{
		Reset();
		mSize = capacity & ~3U;
		uint32 mask = RoundPow2(mSize) - 1;
		mMaskByte = mask;
		mMaskHalf = mask & ~1U;
		mMaskWord = mask & ~3U;
		mData = new uint8[mask + 1]*;
		Fill(fillWith);
	}

	public void Fill(uint32 value)
	{
		for (uint32 address = 0; address < mSize; address += 4)
			*(uint32*)(&mData[address & mMaskWord]) = value;
	}

	public override uint32 ReadByte(uint32 address) => mData[address & mMaskByte];
	public override uint32 ReadHalf(uint32 address) => *(uint16*)(&mData[address & mMaskHalf]);
	public override uint32 ReadWord(uint32 address) => *(uint32*)(&mData[address & mMaskWord]);

	public override void WriteByte(uint32 address, uint32 value) { if (mWritable) mData[address & mMaskByte] = (uint8)value; }
	public override void WriteHalf(uint32 address, uint32 value) { if (mWritable) *(uint16*)(&mData[address & mMaskHalf]) = (uint16)value; }
	public override void WriteWord(uint32 address, uint32 value) { if (mWritable) *(uint32*)(&mData[address & mMaskWord]) = value; }

	// for PS1 GPU rendering at 24bpp
	public uint32 ReadWordUnaligned(uint32 address) => *(uint32*)(&mData[address & mMaskByte]);
}

class Unmapped : MemDevice
{
	public override uint32 ReadByte(uint32 address) => 0;
	public override uint32 ReadHalf(uint32 address) => 0;
	public override uint32 ReadWord(uint32 address) => 0;
	public override void WriteByte(uint32 address, uint32 data) {}
	public override void WriteHalf(uint32 address, uint32 data) {}
	public override void WriteWord(uint32 address, uint32 data) {}
}

class ExpansionRegion : MemDevice
{
	public override uint32 ReadByte(uint32 address) => 0xff;
	public override uint32 ReadHalf(uint32 address) => 0xffff;
	public override uint32 ReadWord(uint32 address) => 0xffffffff;
	public override void WriteByte(uint32 address, uint32 data) {}
	public override void WriteHalf(uint32 address, uint32 data) {}
	public override void WriteWord(uint32 address, uint32 data) {}
}

struct MemPort
{
	public struct Timing { public uint32 first, sequential, widthShift; }

	public uint32 writeDelay;   // n4, 0..F = 1..16 cycles
	public uint32 readDelay;    // n4
	public bool recovery, hold, floating, preStrobe;
	public bool dataWidth;      // 0=8-bit, 1=16-bit
	public bool autoIncrement;
	public uint32 unknown14_15;
	public uint32 addrBits;     // n5
	public uint32 dmaTiming;    // n4
	public bool dmaSelect;
	public bool wait;
	public Timing[4] timing;

	public void Reset() mut
	{
		writeDelay = 0xf; readDelay = 0xf;
		recovery = false; hold = false; floating = false; preStrobe = false;
		dataWidth = false; autoIncrement = false; unknown14_15 = 0; addrBits = 0;
		dmaTiming = 0; dmaSelect = false; wait = false;
		for (int i < 4) timing[i] = default;
	}

	public uint32 CalcAccessTime(bool isWrite, bool isDMA, uint32 bytesCount) mut
	{
		var value = ref timing[(isDMA ? 2 : 0) | (isWrite ? 1 : 0)];
		uint32 accesses = bytesCount != 0 ? (bytesCount + (1U << (int)value.widthShift) - 1) >> (int)value.widthShift : 1;
		return value.first + value.sequential * (accesses - 1);
	}
}

struct BusConfiguration
{
	public uint32 width;
	public bool autoIncrement;
}

class MemoryControl : MemDevice
{
	Ps1 mSys;

	public uint32 mRamValue;

	// cache control (0xfffe0130)
	public bool cLock, cInvalidate, cTagTest, cScratchpadEnable;
	public uint32 cDataSize;
	public bool cDataEnable;
	public uint32 cCodeSize;
	public bool cCodeEnable;
	public bool cInterruptPolarity, cReadPriority, cNoWaitState, cBusGrant, cLoadScheduling, cNoStreaming;
	public uint32 cReserved;

	public MemPort exp1, exp2, exp3, bios, spu, cdrom;
	public uint32 mExp1Base, mExp2Base; // 24-bit values (high byte implied 0x1f)

	// COM delays
	public uint32 com0, com1, com2, com3, comUnused;

	public uint32 mExp1Mask, mExp1Address, mExp2Mask;
	public bool mExp2Enabled;

	public this(Ps1 sys) { mSys = sys; }

	public void Power(bool reset)
	{
		mSys.mBus.mReadLatch = 0;
		mRamValue = 0;
		cLock = false; cInvalidate = false; cTagTest = false; cScratchpadEnable = false; cDataSize = 0; cDataEnable = false;
		cCodeSize = 0; cCodeEnable = false; cInterruptPolarity = false; cReadPriority = false; cNoWaitState = false;
		cBusGrant = false; cLoadScheduling = false; cNoStreaming = false; cReserved = 0;
		mExp1Base = 0x1f000000 & 0xffffff;
		mExp2Base = 0x1f802000 & 0xffffff;
		bios.Reset(); cdrom.Reset(); exp1.Reset(); exp2.Reset(); exp3.Reset(); spu.Reset();
		com0 = 0; com1 = 0; com2 = 0; com3 = 0; comUnused = 0;
		UpdateConfiguration();
	}

	public void UpdateConfiguration()
	{
		mExp1Mask = (1U << (int)Math.Min(exp1.addrBits, 23U)) - 1;
		mExp1Address = (0x1f000000U | (mExp1Base & 0xffffff)) & ~mExp1Mask;
		mExp2Mask = (1U << (int)Math.Min(exp2.addrBits, 13U)) - 1;
		mExp2Enabled = (0x1f000000U | (mExp2Base & 0xffffff)) == 0x1f802000;
		UpdatePortTiming(ref exp1); UpdatePortTiming(ref exp2); UpdatePortTiming(ref exp3);
		UpdatePortTiming(ref bios); UpdatePortTiming(ref spu); UpdatePortTiming(ref cdrom);
	}

	void UpdatePortTiming(ref MemPort port)
	{
		for (int operation < 4)
		{
			bool isWrite = (operation & 1) != 0;
			bool isDMA = (operation & 2) != 0;
			uint32 delay = isWrite ? port.writeDelay : port.readDelay;
			if (isDMA && port.dmaSelect) delay = port.dmaTiming;
			int32 first = 0;
			int32 sequential = 0;
			int32 minimum = 0;

			if (port.recovery)
			{
				first += (int32)com0 - 1;
				sequential += (int32)com0 - 1;
			}
			if (isWrite)
			{
				if (port.hold)
				{
					first += (int32)com1;
					sequential += (int32)com1;
				}
			}
			else
			{
				if (port.floating)
				{
					first += (int32)com2;
					sequential += (int32)com2;
				}
			}
			if (port.preStrobe) minimum = (int32)com3;

			first += (int32)delay + 2;
			sequential += (int32)delay + 2;

			first = Math.Max(first, minimum + 6);
			sequential = Math.Max(sequential, minimum + 2);

			port.timing[operation] = .() { first = (uint32)first, sequential = (uint32)sequential, widthShift = port.dataWidth ? 1 : 0 };
		}
	}

	public override uint32 ReadByte(uint32 address)
	{
		if (address == 0xfffe0130) return ReadWord(address); // must be word-aligned
		return 0;
	}

	public override uint32 ReadHalf(uint32 address)
	{
		if (address == 0xfffe0130) return ReadWord(address);
		return 0;
	}

	uint32 ReadPort(MemPort port, bool exp1Port = false)
	{
		uint32 value = 0;
		value |= port.writeDelay & 15;
		value |= (port.readDelay & 15) << 4;
		value |= port.recovery ? 1U << 8 : 0;
		value |= port.hold ? 1U << 9 : 0;
		value |= port.floating ? 1U << 10 : 0;
		value |= port.preStrobe ? 1U << 11 : 0;
		value |= port.dataWidth ? 1U << 12 : 0;
		value |= port.autoIncrement ? 1U << 13 : 0;
		value |= (port.unknown14_15 & 3) << 14;
		value |= (port.addrBits & 31) << 16;
		value |= (port.dmaTiming & 15) << 24;
		value |= port.dmaSelect ? 1U << 29 : 0;
		if (exp1Port) value |= port.wait ? 1U << 31 : 0;
		return value;
	}

	void WritePort(ref MemPort port, uint32 data)
	{
		port.writeDelay = data & 15;
		port.readDelay = (data >> 4) & 15;
		port.recovery = ((data >> 8) & 1) != 0;
		port.hold = ((data >> 9) & 1) != 0;
		port.floating = ((data >> 10) & 1) != 0;
		port.preStrobe = ((data >> 11) & 1) != 0;
		port.dataWidth = ((data >> 12) & 1) != 0;
		port.autoIncrement = ((data >> 13) & 1) != 0;
		port.unknown14_15 = (data >> 14) & 3;
		port.addrBits = (data >> 16) & 31;
		port.dmaTiming = (data >> 24) & 15;
		port.dmaSelect = ((data >> 29) & 1) != 0;
	}

	public override uint32 ReadWord(uint32 address)
	{
		uint32 data = 0;

		if (address == 0x1f801000) return 0x1f000000 | (mExp1Base & 0xffffff);
		if (address == 0x1f801004) return 0x1f000000 | (mExp2Base & 0xffffff);
		if (address == 0x1f801060) return mRamValue;

		if (address == 0xfffe0130)
		{
			data |= cLock ? 1U : 0;
			data |= cInvalidate ? 2U : 0;
			data |= cTagTest ? 4U : 0;
			data |= cScratchpadEnable ? 8U : 0;
			data |= (cDataSize & 1) << 4;
			data |= ((cDataSize >> 1) & 1) << 5;
			data |= cDataEnable ? 1U << 7 : 0;
			data |= (cCodeSize & 1) << 8;
			data |= ((cCodeSize >> 1) & 1) << 9;
			data |= cCodeEnable ? 1U << 11 : 0;
			data |= cInterruptPolarity ? 1U << 12 : 0;
			data |= cReadPriority ? 1U << 13 : 0;
			data |= cNoWaitState ? 1U << 14 : 0;
			data |= cBusGrant ? 1U << 15 : 0;
			data |= cLoadScheduling ? 1U << 16 : 0;
			data |= cNoStreaming ? 1U << 17 : 0;
			data |= (cReserved & 0x3fff) << 18;
			return data;
		}

		if (address == 0x1f801008) return ReadPort(exp1, true);
		if (address == 0x1f80100c) return ReadPort(exp3);
		if (address == 0x1f801010) return ReadPort(bios);
		if (address == 0x1f801014) return ReadPort(spu);
		if (address == 0x1f801018) return ReadPort(cdrom);
		if (address == 0x1f80101c) return ReadPort(exp2);

		if (address == 0x1f801020)
		{
			data |= com0 & 15;
			data |= (com1 & 15) << 4;
			data |= (com2 & 15) << 8;
			data |= (com3 & 15) << 12;
			data |= (comUnused & 3) << 16;
			return data;
		}

		return data;
	}

	public override void WriteByte(uint32 address, uint32 data)
	{
		if (address == 0xfffe0130) WriteWord(address, data);
	}

	public override void WriteHalf(uint32 address, uint32 data)
	{
		if (address == 0xfffe0130) WriteWord(address, data);
	}

	public override void WriteWord(uint32 address, uint32 data)
	{
		if (address == 0x1f801000)
		{
			mExp1Base = data & 0xffffff;
			UpdateConfiguration();
			return;
		}

		if (address == 0x1f801004)
		{
			mExp2Base = data & 0xffffff;
			UpdateConfiguration();
			return;
		}

		if (address == 0x1f801060)
		{
			mRamValue = data;
			return;
		}

		if (address == 0xfffe0130)
		{
			cLock = (data & 1) != 0;
			cInvalidate = (data & 2) != 0;
			cTagTest = (data & 4) != 0;
			cScratchpadEnable = (data & 8) != 0;
			cDataSize = (data >> 4) & 3;
			cDataEnable = ((data >> 7) & 1) != 0;
			cCodeSize = (data >> 8) & 3;
			cCodeEnable = ((data >> 11) & 1) != 0;
			cInterruptPolarity = ((data >> 12) & 1) != 0;
			cReadPriority = ((data >> 13) & 1) != 0;
			cNoWaitState = ((data >> 14) & 1) != 0;
			cBusGrant = ((data >> 15) & 1) != 0;
			cLoadScheduling = ((data >> 16) & 1) != 0;
			cNoStreaming = ((data >> 17) & 1) != 0;
			cReserved = (data >> 18) & 0x3fff;

			mSys.mCpu.mIcache.Enable(cCodeEnable);
			return;
		}

		if (address == 0x1f801008) { WritePort(ref exp1, data); exp1.wait = ((data >> 31) & 1) != 0; UpdateConfiguration(); return; }
		if (address == 0x1f80100c) { WritePort(ref exp3, data); UpdateConfiguration(); return; }
		if (address == 0x1f801010) { WritePort(ref bios, data); UpdateConfiguration(); return; }
		if (address == 0x1f801014) { WritePort(ref spu, data); UpdateConfiguration(); return; }
		if (address == 0x1f801018) { WritePort(ref cdrom, data); UpdateConfiguration(); return; }
		if (address == 0x1f80101c) { WritePort(ref exp2, data); UpdateConfiguration(); return; }

		if (address == 0x1f801020)
		{
			com0 = data & 15;
			com1 = (data >> 4) & 15;
			com2 = (data >> 8) & 15;
			com3 = (data >> 12) & 15;
			comUnused = (data >> 16) & 3;
			UpdateConfiguration();
			return;
		}
	}
}

// System Bus
class Bus
{
	public const uint32 InternalRegisterAccessTime = 4;
	public const uint32 DevicePortAccessTime = 2;

	Ps1 mSys;
	public uint32 mReadLatch;

	public this(Ps1 sys) { mSys = sys; }

	public IMem Mmio(uint32 address)
	{
		let s = mSys;
		let mem = s.mMemory;
		if (address <= 0x007fffff) return s.mCpu.mRam;
		if (address >= 0x1fc00000) return s.mBios;
		if ((address & 0xfffffc00) == 0x1f800000) return s.mCpu.mScratchpad;
		if (address >= 0x1f801000 && address <= 0x1f801023) return mem;
		if (address >= 0x1f801060 && address <= 0x1f801063) return mem;

		if (s.mCpu.Active) s.mCpu.IoSynchronize();

		if (address >= 0x1f801070 && address <= 0x1f801077) return s.mInterrupt;
		if ((address & ~mem.mExp1Mask) == mem.mExp1Address) return s.mExpansion1;
		if ((address & 0xfffffff0) >= 0x1f801040 && (address & 0xfffffff0) <= 0x1f80105f) return s.mPeripheral;
		if ((address & 0xfffffff0) >= 0x1f801080 && (address & 0xfffffff0) <= 0x1f8010ff) return s.mDma;
		if ((address & 0xfffffff0) >= 0x1f801100 && (address & 0xfffffff0) <= 0x1f80113f) return s.mTimer;
		if (address >= 0x1f801800 && address <= 0x1f801803) return s.mDisc;
		if (address >= 0x1f801810 && address <= 0x1f801817) return s.mGpu;
		if (address >= 0x1f801820 && address <= 0x1f801827) return s.mMdec;
		if ((address & 0xfffffc00) == 0x1f801c00) return s.mSpu;
		if (mem.mExp2Enabled && (address & ~mem.mExp2Mask) == 0x1f802000) return s.mExpansion2;
		if ((address & 0xffe00000) == 0x1fa00000) return s.mExpansion3;

		return s.mUnmapped;
	}

	public BusConfiguration GetBusConfiguration(uint32 addressIn)
	{
		uint32 address = addressIn & 0x1fffffff;
		let mem = mSys.mMemory;

		if (address <= 0x007fffff) return default;
		if (address >= 0x1fc00000) return FromPort(mem.bios);
		if ((address & 0xfffffc00) == 0x1f800000) return default;
		if (address >= 0x1f801000 && address <= 0x1f801023) return default;
		if (address >= 0x1f801060 && address <= 0x1f801063) return default;
		if (address >= 0x1f801070 && address <= 0x1f801077) return default;
		if ((address & ~mem.mExp1Mask) == mem.mExp1Address) return FromPort(mem.exp1);
		if ((address & 0xfffffff0) >= 0x1f801040 && (address & 0xfffffff0) <= 0x1f80105f) return default;
		if ((address & 0xfffffff0) >= 0x1f801080 && (address & 0xfffffff0) <= 0x1f8010ff) return default;
		if ((address & 0xfffffff0) >= 0x1f801100 && (address & 0xfffffff0) <= 0x1f80113f) return default;
		if (address >= 0x1f801800 && address <= 0x1f801803) return FromPort(mem.cdrom);
		if (address >= 0x1f801810 && address <= 0x1f801827) return default;
		if ((address & 0xfffffc00) == 0x1f801c00)
		{
			var configuration = FromPort(mem.spu);
			configuration.width = Sz.Half;
			return configuration;
		}
		if (mem.mExp2Enabled && (address & ~mem.mExp2Mask) == 0x1f802000) return FromPort(mem.exp2);
		if ((address & 0xffe00000) == 0x1fa00000) return FromPort(mem.exp3);
		return default;
	}

	static BusConfiguration FromPort(MemPort port)
	{
		BusConfiguration result = default;
		result.width = port.dataWidth ? (uint32)Sz.Half : (uint32)Sz.Byte;
		result.autoIncrement = port.autoIncrement;
		return result;
	}

	public uint32 CalcAccessTime(bool isWrite, bool isDMA, uint32 addressIn, uint32 bytesCount = 0)
	{
		uint32 address = addressIn & 0x1fffffff;
		uint32 words = (bytesCount > 0) ? ((bytesCount + 3) / 4) : 1;
		let mem = mSys.mMemory;

		if (address <= 0x007fffff)
		{
			if (isDMA)
			{
				// Hyper-Page DMA mode for DRAM: ~1 cycle per 32-bit word
				const uint32 wordsPerRow = 16;
				const uint32 rowPenalty = 1; // 1 extra cycle per row
				uint32 rows = (words + wordsPerRow - 1) / wordsPerRow;
				return words + rows * rowPenalty;
			}

			if (isWrite) return 4 * words;

			return 3 + words;
		}

		if (address >= 0x1fc00000) return mem.bios.CalcAccessTime(isWrite, isDMA, bytesCount);
		if ((address & ~mem.mExp1Mask) == mem.mExp1Address) return mem.exp1.CalcAccessTime(isWrite, isDMA, bytesCount);
		uint32 internalTime = isDMA ? 1 : InternalRegisterAccessTime;
		uint32 devicePortTime = isDMA ? 1 : DevicePortAccessTime;
		if (address >= 0x1f801070 && address <= 0x1f801077) return internalTime * words;
		if ((address & 0xfffffff0) >= 0x1f801100 && (address & 0xfffffff0) <= 0x1f80113f) return internalTime * words;
		if (address >= 0x1f801800 && address <= 0x1f801803) return mem.cdrom.CalcAccessTime(isWrite, isDMA, bytesCount);
		if (address >= 0x1f801810 && address <= 0x1f801817) return devicePortTime * words;
		if (address >= 0x1f801820 && address <= 0x1f801827) return devicePortTime * words;
		if ((address & 0xfffffc00) == 0x1f801c00) return mem.spu.CalcAccessTime(isWrite, isDMA, bytesCount);
		if (mem.mExp2Enabled && (address & ~mem.mExp2Mask) == 0x1f802000) return mem.exp2.CalcAccessTime(isWrite, isDMA, bytesCount);
		if ((address & 0xffe00000) == 0x1fa00000) return mem.exp3.CalcAccessTime(isWrite, isDMA, bytesCount);

		return devicePortTime * words;
	}

	static bool Reads32BitBus(uint32 address)
	{
		if (address >= 0x1f801000 && address <= 0x1f801023) return true;
		if (address >= 0x1f801060 && address <= 0x1f801063) return true;
		if (address >= 0x1f801070 && address <= 0x1f801077) return true;

		uint32 timer = address & 0x1fffffcc;
		if (timer >= 0x1f801100 && timer <= 0x1f801108) return true;

		if ((address & 0x1fffff8c) == 0x1f801080) return true;
		if ((address & 0x1fffff8c) == 0x1f801088) return true;
		if ((address & 0x1fffff8c) == 0x1f80108c) return true;
		if ((address & ~3U) == 0x1f8010f0) return true;
		if ((address & ~3U) == 0x1f8010f4) return true;
		if (address >= 0x1f801810 && address <= 0x1f801817) return true;
		if (address >= 0x1f801820 && address <= 0x1f801827) return true;

		return false;
	}

	static bool Reads16BitBus(uint32 address) => address >= 0x1f801040 && address <= 0x1f80105f;

	public uint32 Read(int size, uint32 addressIn)
	{
		uint32 address = addressIn & 0x1fffffff;

		var configuration = GetBusConfiguration(address);
		uint32 busWidth = configuration.width;

		if (size == Sz.Byte)
		{
			if (busWidth == (uint32)Sz.Half)
			{
				uint32 aligned = address & ~1U;
				uint32 data = Mmio(aligned).ReadCycle(aligned, Sz.Half);
				if ((address & 2) != 0) mReadLatch = (mReadLatch & 0x0000ffff) | (data << 16);
				else mReadLatch = (mReadLatch & 0xffff0000) | (data << 0);
				return data >> (int)(8 * (address & 1));
			}
			if (busWidth == (uint32)Sz.Byte) return Mmio(address).ReadCycle(address, Sz.Byte);
			if (Reads32BitBus(address))
			{
				uint32 aligned = address & ~3U;
				return Mmio(aligned).ReadCycle(aligned, Sz.Word) >> (int)(8 * (address & 3));
			}
			if (Reads16BitBus(address))
			{
				uint32 aligned = address & ~1U;
				return Mmio(aligned).ReadCycle(aligned, Sz.Half) >> (int)(8 * (address & 1));
			}
		}

		if (size == Sz.Half)
		{
			if (busWidth == (uint32)Sz.Byte)
			{
				uint32 b0 = Mmio(address).ReadCycle(address, Sz.Byte);
				uint32 a1 = address + (configuration.autoIncrement ? busWidth : 0);
				uint32 b1 = Mmio(a1).ReadCycle(a1, Sz.Byte);
				return b0 | (b1 << 8);
			}
			if (busWidth == (uint32)Sz.Half)
			{
				uint32 data = Mmio(address).ReadCycle(address, Sz.Half);
				if ((address & 2) != 0) mReadLatch = (mReadLatch & 0x0000ffff) | (data << 16);
				else mReadLatch = (mReadLatch & 0xffff0000) | (data << 0);
				return data;
			}
			if (Reads32BitBus(address))
			{
				uint32 aligned = address & ~3U;
				return Mmio(aligned).ReadCycle(aligned, Sz.Word) >> (int)(8 * (address & 3));
			}
		}

		if (size == Sz.Word)
		{
			if (busWidth == (uint32)Sz.Byte)
			{
				uint32 inc = configuration.autoIncrement ? busWidth : 0;
				uint32 b0 = Mmio(address).ReadCycle(address, Sz.Byte);
				uint32 b1 = Mmio(address + inc * 1).ReadCycle(address + inc * 1, Sz.Byte);
				uint32 b2 = Mmio(address + inc * 2).ReadCycle(address + inc * 2, Sz.Byte);
				uint32 b3 = Mmio(address + inc * 3).ReadCycle(address + inc * 3, Sz.Byte);
				return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24);
			}

			if (busWidth == (uint32)Sz.Half)
			{
				uint32 nextAddress = address + (configuration.autoIncrement ? busWidth : 0);
				uint32 lower = Mmio(address).ReadCycle(address, Sz.Half);
				uint32 upper = Mmio(nextAddress).ReadCycle(nextAddress, Sz.Half);
				mReadLatch = lower | (upper << 16);
				return mReadLatch;
			}
		}

		return Mmio(address).ReadCycle(address, size);
	}

	public void Write(int size, uint32 addressIn, uint32 data)
	{
		uint32 address = addressIn & 0x1fffffff;

		// ignoresWrite
		if ((address >= 0x1f8010f8 && address <= 0x1f8010ff) || (address >= 0x1f801e80 && address <= 0x1f801fff)) return;

		var configuration = GetBusConfiguration(address);
		uint32 busWidth = configuration.width;
		uint32 mask = (1U << size) - 1;

		bool writes32 = Reads32BitBus(address); // writes32BitBus has the same address list
		bool writes16 = address >= 0x1f801040 && address <= 0x1f80105f;

		if (size == Sz.Byte)
		{
			if (busWidth == (uint32)Sz.Half)
			{
				uint32 aligned = address & ~1U;
				Mmio(aligned).WriteCycle(aligned, data << (int)(8 * (address & 1)), Sz.Half, 1U << (int)(address & 1));
				return;
			}
			if (busWidth == (uint32)Sz.Byte) { Mmio(address).WriteCycle(address, data, Sz.Byte, 1); return; }
			if (writes32)
			{
				uint32 aligned = address & ~3U;
				Mmio(aligned).WriteCycle(aligned, data << (int)(8 * (address & 3)), Sz.Word, mask << (int)(address & 3));
				return;
			}
			if (writes16)
			{
				uint32 aligned = address & ~1U;
				Mmio(aligned).WriteCycle(aligned, data << (int)(8 * (address & 1)), Sz.Half, 1U << (int)(address & 1));
				return;
			}
		}

		if (size == Sz.Half)
		{
			if (busWidth == (uint32)Sz.Byte)
			{
				Mmio(address).WriteCycle(address, data >> 0, Sz.Byte, 1);
				uint32 a1 = address + (configuration.autoIncrement ? busWidth : 0);
				Mmio(a1).WriteCycle(a1, data >> 8, Sz.Byte, 1);
				return;
			}
			if (busWidth == (uint32)Sz.Half) { Mmio(address).WriteCycle(address, data, Sz.Half, 3); return; }
			if (writes32)
			{
				uint32 aligned = address & ~3U;
				Mmio(aligned).WriteCycle(aligned, data << (int)(8 * (address & 3)), Sz.Word, mask << (int)(address & 3));
				return;
			}
		}

		if (size == Sz.Word)
		{
			if (busWidth == (uint32)Sz.Byte)
			{
				uint32 inc = configuration.autoIncrement ? busWidth : 0;
				Mmio(address).WriteCycle(address, data >> 0, Sz.Byte, 1);
				Mmio(address + inc * 1).WriteCycle(address + inc * 1, data >> 8, Sz.Byte, 1);
				Mmio(address + inc * 2).WriteCycle(address + inc * 2, data >> 16, Sz.Byte, 1);
				Mmio(address + inc * 3).WriteCycle(address + inc * 3, data >> 24, Sz.Byte, 1);
				return;
			}

			if (busWidth == (uint32)Sz.Half)
			{
				uint32 nextAddress = address + (configuration.autoIncrement ? busWidth : 0);
				Mmio(address).WriteCycle(address, data >> 0, Sz.Half, 3);
				Mmio(nextAddress).WriteCycle(nextAddress, data >> 16, Sz.Half, 3);
				return;
			}
		}

		Mmio(address).WriteCycle(address, data, size, mask);
	}
}
