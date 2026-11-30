// Copyright (c) 2004-2025 ares team, Near et al.
// Licensed under the ISC license; see ../../LICENSE-ares.txt.
// Port of ares/n64/pi (pi.cpp, io.cpp, dma.cpp, bus.hpp, device.hpp): Peripheral Interface.
using System;
using System.Collections;

namespace BeefEmu.N64;

// ares: PIDeviceTiming
struct PiTiming
{
	public uint8 latency;
	public uint8 pulseWidth;
	public uint8 releaseDuration; // n2

	public bool FasterThan(PiTiming other)
	{
		return latency >= other.latency
			&& pulseWidth >= other.pulseWidth
			&& releaseDuration >= other.releaseDuration;
	}
}

// ares: PIDevice. PiReadHalf returns -1 for `nothing` (open bus), else the 16-bit value.
interface IPiDevice
{
	bool PiAddress(uint32 address, PiTiming timing);
	int32 PiReadHalf(PiTiming timing);
	void PiWriteHalf(uint16 data, PiTiming timing);
}

class Pi
{
	struct Bsd
	{
		public uint8 latency, pulseWidth;
		public uint8 pageSize;        // n4
		public uint8 releaseDuration; // n2
	}

	struct DeviceEntry
	{
		public uint32 priority;
		public IPiDevice device;
	}

	N64System mSys;

	public bool mDmaBusy, mIoBusy, mError, mInterrupt;
	public uint32 mDramAddress, mPbusAddress, mReadLength, mWriteLength, mBusLatch;
	public uint64 mOriginPc;
	Bsd mBsd1, mBsd2;
	List<DeviceEntry> mDevices = new .() ~ delete _;
	int mBusDevice = -1;
	PiTiming mBusTiming;

	public this(N64System sys) { mSys = sys; }

	public void Power()
	{
		mDmaBusy = mIoBusy = mError = mInterrupt = false;
		mDramAddress = mPbusAddress = mReadLength = mWriteLength = mBusLatch = 0;
		mOriginPc = 0;
		mBsd1 = default;
		mBsd2 = default;
		mBusDevice = -1;
		mBusTiming = default;
	}

	public void Unload()
	{
		mDevices.Clear();
		mBusDevice = -1;
	}

	// bus.hpp
	public void Attach(IPiDevice device, uint32 priority)
	{
		int index = 0;
		while (index < mDevices.Count && mDevices[index].priority <= priority) index++;
		if (mBusDevice >= index) mBusDevice++;
		DeviceEntry entry = .();
		entry.priority = priority;
		entry.device = device;
		mDevices.Insert(index, entry);
	}

	public void Detach(IPiDevice device)
	{
		for (int i < mDevices.Count)
		{
			if (mDevices[i].device != device) continue;
			mDevices.RemoveAt(i);
			if (mBusDevice == i) mBusDevice = -1;
			else if (mBusDevice > i) mBusDevice--;
			return;
		}
	}

	ref Bsd BsdForAddress(uint32 address)
	{
		let top = address >> 24;
		if (top == 0x05 || (top >= 0x08 && top <= 0x0F)) return ref mBsd2;
		return ref mBsd1;
	}

	void BusAddress(uint32 addressIn)
	{
		let address = addressIn & ~1U;
		mBusLatch = (uint32)(uint16)address << 16 | (uint16)address;
		let bsd = ref BsdForAddress(address);
		mBusTiming = .() { latency = bsd.latency, pulseWidth = bsd.pulseWidth, releaseDuration = bsd.releaseDuration };
		mBusDevice = -1;
		for (int i < mDevices.Count)
		{
			if (mDevices[i].device.PiAddress(address, mBusTiming))
			{
				mBusDevice = i;
				break;
			}
		}
	}

	uint16 BusReadHalf()
	{
		if (mBusDevice >= 0)
		{
			let data = mDevices[mBusDevice].device.PiReadHalf(mBusTiming);
			if (data >= 0) mBusLatch = (uint32)data << 16 | (uint32)data;
		}
		return (uint16)mBusLatch;
	}

	void BusWriteHalf(uint16 data)
	{
		if (!mIoBusy) mBusLatch = (uint32)data << 16 | data;
		if (mBusDevice >= 0) mDevices[mBusDevice].device.PiWriteHalf(data, mBusTiming);
	}

	public uint32 ReadWord(uint32 address)
	{
		if (address <= 0x046f'ffff) return IoRead(address);

		if (mIoBusy)
		{
			mSys.Unusual("[PI::readWord] PI read will not behave as expected because PI writing is in progress");
			mSys.mCpu.Step(WriteForceFinish() * 2);
			return mBusLatch;
		}
		mSys.mCpu.Step(250 * 2);
		BusAddress(address);
		uint32 data = (uint32)BusReadHalf() << 16;
		mBusLatch = data | BusReadHalf();
		mPbusAddress = (address + 4) & ~1U;
		return mBusLatch;
	}

	public void WriteWord(uint32 address, uint32 data)
	{
		if (address <= 0x046f'ffff) { IoWrite(address, data); return; }

		if (mIoBusy) return;
		mIoBusy = true;
		mPbusAddress = (address + 4) & ~1U;
		mSys.mQueue.Insert(QueueEvent.PI_BUS_Write, 400);
		BusAddress(address);
		mBusLatch = data;
		BusWriteHalf((uint16)(data >> 16));
		BusWriteHalf((uint16)data);
	}

	public void WriteFinished()
	{
		mIoBusy = false;
	}

	public uint32 WriteForceFinish()
	{
		mIoBusy = false;
		return mSys.mQueue.Remove(QueueEvent.PI_BUS_Write);
	}

	// io.cpp
	public uint32 IoRead(uint32 address)
	{
		let index = (address & 0x3f) >> 2;
		uint32 data = 0;

		switch (index)
		{
		case 0: data = mDramAddress;  // PI_DRAM_ADDRESS
		case 1: data = mPbusAddress;  // PI_CART_ADDRESS
		case 2: data = mReadLength;   // PI_READ_LENGTH
		case 3: data = mWriteLength;  // PI_WRITE_LENGTH
		case 4: // PI_STATUS
			if (mDmaBusy) data |= 1;
			if (mIoBusy) data |= 2;
			if (mError) data |= 4;
			if (mInterrupt) data |= 8;
		case 5: data = mBsd1.latency;
		case 6: data = mBsd1.pulseWidth;
		case 7: data = mBsd1.pageSize;
		case 8: data = mBsd1.releaseDuration;
		case 9: data = mBsd2.latency;
		case 10: data = mBsd2.pulseWidth;
		case 11: data = mBsd2.pageSize;
		case 12: data = mBsd2.releaseDuration;
		case 13, 14: data = mBusLatch;
		}
		return data;
	}

	public void IoWrite(uint32 address, uint32 data)
	{
		let index = (address & 0x3f) >> 2;

		// only PI_STATUS can be written while PI is busy
		if (index != 4 && (mDmaBusy || mIoBusy))
		{
			mError = true;
			return;
		}

		switch (index)
		{
		case 0: mDramAddress = (data & 0xff'ffff) & ~1U; // PI_DRAM_ADDRESS
		case 1: mPbusAddress = data & ~1U;              // PI_PBUS_ADDRESS
		case 2: // PI_READ_LENGTH
			mReadLength = data & 0xff'ffff;
			mDmaBusy = true;
			mOriginPc = mSys.mCpu.Pc;
			mSys.mQueue.Insert(QueueEvent.PI_DMA_Read, DmaDuration(true));
			DmaRead();
		case 3: // PI_WRITE_LENGTH
			mWriteLength = data & 0xff'ffff;
			mDmaBusy = true;
			mOriginPc = mSys.mCpu.Pc;
			mSys.mQueue.Insert(QueueEvent.PI_DMA_Write, DmaDuration(false));
			DmaWrite();
		case 4: // PI_STATUS
			if ((data & 1) != 0)
			{
				mDmaBusy = false;
				mError = false;
				mSys.mQueue.Remove(QueueEvent.PI_DMA_Read);
				mSys.mQueue.Remove(QueueEvent.PI_DMA_Write);
			}
			if ((data & 2) != 0)
			{
				mInterrupt = false;
				mSys.mMi.Lower(.PI);
			}
		case 5: mBsd1.latency = (uint8)data;
		case 6: mBsd1.pulseWidth = (uint8)data;
		case 7: mBsd1.pageSize = (uint8)(data & 0xf);
		case 8: mBsd1.releaseDuration = (uint8)(data & 3);
		case 9: mBsd2.latency = (uint8)data;
		case 10: mBsd2.pulseWidth = (uint8)data;
		case 11: mBsd2.pageSize = (uint8)(data & 0xf);  // ares: n4 pageSize <- data.bit(0,7)
		case 12: mBsd2.releaseDuration = (uint8)(data & 3);
		}
	}

	// dma.cpp
	void DmaRead()
	{
		mReadLength = (mReadLength | 1) + 1;

		let bsd = ref BsdForAddress(mPbusAddress);
		uint32 pageMask = (1U << (bsd.pageSize + 2)) - 1;
		BusAddress(mPbusAddress);

		let ram = mSys.mRdram;
		for (uint32 address = 0; address < mReadLength; address += 2)
		{
			uint32 cursor = mPbusAddress + address;
			if (address != 0 && (cursor & pageMask) == 0) BusAddress(cursor);
			uint16 data = (uint16)ram.Read(Sz.Half, mDramAddress + address, .PI_DMA);
			BusWriteHalf(data);
		}
	}

	void DmaWrite()
	{
		uint8[128] mem = ?;
		int32 length = (int32)mWriteLength + 1;
		int32 maxBlockSize = 128;
		bool firstBlock = true;

		let bsd = ref BsdForAddress(mPbusAddress);
		uint32 pageMask = (1U << (bsd.pageSize + 2)) - 1;
		bool addressSelected = false;
		let ram = mSys.mRdram;

		while (length > 0)
		{
			int32 misalign = (int32)(mDramAddress & 7);
			int32 distEndOfRow = 0x800 - (int32)(mDramAddress & 0x7ff);
			int32 blockLen = Math.Min(maxBlockSize - misalign, distEndOfRow);
			int32 curLen = Math.Min(length, blockLen);

			for (int32 i = 0; i < curLen; i += 2)
			{
				if (!addressSelected || (mPbusAddress & pageMask) == 0)
				{
					BusAddress(mPbusAddress);
					addressSelected = true;
				}
				uint16 data = BusReadHalf();
				mem[i + 0] = (uint8)(data >> 8);
				mem[i + 1] = (uint8)(data >> 0);
				mPbusAddress += 2;
				length -= 2;
			}

			if (firstBlock && curLen < 127 - misalign)
			{
				for (int32 i = 0; i < curLen - misalign; i++)
				{
					ram.Write(Sz.Byte, mDramAddress++, mem[i], .PI_DMA);
				}
			}
			else
			{
				for (int32 i = 0; i < curLen - misalign; i += 2)
				{
					ram.Write(Sz.Byte, mDramAddress++, mem[i + 0], .PI_DMA);
					ram.Write(Sz.Byte, mDramAddress++, mem[i + 1], .PI_DMA);
				}
			}

			mDramAddress = (mDramAddress + 7) & ~7U;
			if (curLen <= 8) { int32 wl = 127; wl -= misalign; mWriteLength = (uint32)wl; } else mWriteLength = 127;
			firstBlock = false;
			maxBlockSize = distEndOfRow < 8 ? 128 - misalign : 128;
		}
	}

	public void DmaFinished()
	{
		mDmaBusy = false;
		mInterrupt = true;
		mSys.mMi.Raise(.PI);
	}

	uint32 DmaDuration(bool read)
	{
		uint32 len = read ? mReadLength : mWriteLength;
		len = (len | 1) + 1;

		let bsd = ref BsdForAddress(mPbusAddress);

		int32 pageShift = bsd.pageSize + 2;
		uint32 pageSize = 1U << pageShift;
		uint32 pageMask = pageSize - 1;
		uint32 pbusFirst = mPbusAddress;
		uint32 pbusLast = mPbusAddress + len - 2;

		uint32 pbusFirstPage = pbusFirst >> pageShift;
		uint32 pbusLastPage = pbusLast >> pageShift;
		uint32 pbusPages = pbusLastPage - pbusFirstPage + 1;
		int32 numBuffers = 0;
		int32 partialBytes = 0;

		if (pbusFirstPage == pbusLastPage)
		{
			if (len == 128) numBuffers = 1;
			else partialBytes = (int32)len;
		}
		else
		{
			bool fullFirst = (pbusFirst & pageMask) == 0;
			bool fullLast = ((pbusLast + 2) & pageMask) == 0;

			if (fullFirst) numBuffers++;
			else partialBytes += (int32)(pageSize - (pbusFirst & pageMask));
			if (fullLast) numBuffers++;
			else partialBytes += (int32)((pbusLast & pageMask) + 2);

			if (pbusFirstPage + 1 < pbusLastPage)
				numBuffers += (int32)((pbusPages - 2) * pageSize / 128);
		}

		uint32 cycles = 0;
		cycles += (14U + (uint32)bsd.latency + 1) * pbusPages;
		cycles += ((uint32)bsd.pulseWidth + 1 + (uint32)bsd.releaseDuration + 1) * len / 2;
		cycles += (uint32)numBuffers * 28;
		cycles += (uint32)partialBytes * 1;
		return cycles * 3;
	}
}
