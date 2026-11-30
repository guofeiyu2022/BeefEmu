// Copyright (c) 2004-2025 ares team, Near et al.
// Licensed under the ISC license; see ../../LICENSE-ares.txt.
// Port of ares/n64/si (si.cpp, io.cpp, dma.cpp): Serial Interface (PIF RAM DMA).
using System;

namespace BeefEmu.N64;

class Si
{
	N64System mSys;

	public uint32 mDramAddress;   // n24
	public uint32 mReadAddress;   // n32
	public uint32 mWriteAddress;  // n32
	public uint32 mBusLatch;
	public bool mDmaBusy, mIoBusy, mReadPending;
	public uint32 mPchState;      // n4
	public uint32 mDmaState;      // n4
	public bool mDmaError, mInterrupt;

	public this(N64System sys) { mSys = sys; }

	public void Power()
	{
		mDramAddress = mReadAddress = mWriteAddress = mBusLatch = 0;
		mDmaBusy = mIoBusy = mReadPending = mDmaError = mInterrupt = false;
		mPchState = mDmaState = 0;
	}

	// dma.cpp
	public void DmaRead()
	{
		mSys.mPif.DmaRead(mReadAddress, mDramAddress);
		mDmaBusy = false;
		mPchState = 0;
		mDmaState = 0;
		mInterrupt = true;
		mSys.mMi.Raise(.SI);
	}

	public void DmaWrite()
	{
		mSys.mPif.DmaWrite(mWriteAddress, mDramAddress);
		mDmaBusy = false;
		mPchState = 0;
		mDmaState = 0;
		mInterrupt = true;
		mSys.mMi.Raise(.SI);
	}

	// io.cpp
	public uint32 ReadWord(uint32 address)
	{
		if (address <= 0x048f'ffff) return IoRead(address);

		if (mIoBusy)
		{
			WriteForceFinish(); // technically, we should wait until Queue::SI_BUS_Write
			return mBusLatch;
		}
		return mSys.mPif.ReadWord(address);
	}

	public uint32 IoRead(uint32 address)
	{
		let index = (address & 0x1f) >> 2;
		uint32 data = 0;

		switch (index)
		{
		case 0: data = mDramAddress & 0xff'ffff; // SI_DRAM_ADDRESS
		case 1: data = mReadAddress;             // SI_PIF_ADDRESS_READ64B
		case 4: data = mWriteAddress;            // SI_PIF_ADDRESS_WRITE64B
		case 6: // SI_STATUS
			if (mDmaBusy) data |= 1 << 0;
			if (mIoBusy) data |= 1 << 1;
			if (mReadPending) data |= 1 << 2;
			if (mDmaError) data |= 1 << 3;
			data |= (mPchState & 0xf) << 4;
			data |= (mDmaState & 0xf) << 8;
			if (mInterrupt) data |= 1 << 12;
			mSys.mCpu.ForceSynchronize();
		}
		return data;
	}

	public void WriteWord(uint32 address, uint32 data)
	{
		if (address <= 0x048f'ffff) { IoWrite(address, data); return; }

		if (mIoBusy) return;
		mIoBusy = true;
		mDmaBusy = true;
		mPchState = 0xb;
		mDmaState = 0x9;
		mBusLatch = data;
		mSys.mQueue.Insert(QueueEvent.SI_BUS_Write, 2150 * 3);
		mSys.mPif.WriteWord(address, data);
	}

	public void IoWrite(uint32 address, uint32 data)
	{
		let index = (address & 0x1f) >> 2;

		switch (index)
		{
		case 0: mDramAddress = (data & 0xff'ffff) & ~7U; // SI_DRAM_ADDRESS
		case 1: // SI_PIF_ADDRESS_READ64B
			mReadAddress = data & ~1U;
			mDmaBusy = true;
			mDmaState = 1;
			mPchState = 4;
			uint32 cycles = mSys.mPif.EstimateTiming();
			mSys.mQueue.Insert(QueueEvent.SI_DMA_Read, cycles * 3);
		case 4: // SI_PIF_ADDRESS_WRITE64B
			mWriteAddress = data & ~1U;
			mDmaBusy = true;
			mDmaState = 4;
			mPchState = 1;
			mSys.mQueue.Insert(QueueEvent.SI_DMA_Write, 4065 * 3);
		case 6: // SI_STATUS
			mInterrupt = false;
			mSys.mMi.Lower(.SI);
		}
	}

	public void WriteFinished()
	{
		mIoBusy = false;
		mDmaBusy = false;
		mPchState = 0;
		mDmaState = 0;
		mInterrupt = true;
		mSys.mMi.Raise(.SI);
	}

	public void WriteForceFinish()
	{
		mIoBusy = false;
		mSys.mQueue.Remove(QueueEvent.SI_BUS_Write);
	}
}
