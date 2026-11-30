// Copyright (c) 2004-2025 ares team, Near et al.
// Licensed under the ISC license; see ../../LICENSE-ares.txt.
// Port of ares/n64/rdp (rdp.cpp, io.cpp) with the command intake of ares' vulkan.cpp: DPC/DPS registers, command FIFO,
// Sync_Full interrupt. Drawing is done by RdpRenderer (Rdp*.bf), a CPU port of ParaLLEl-RDP
// (MIT license, Copyright (c) 2020 Themaister; see ../../LICENSE-parallel-rdp.txt).
using System;

namespace BeefEmu.N64;

class Rdp
{
	N64System mSys;
	public int64 mClock;

	// struct Command (n24 fields)
	public uint32 mStart, mEnd, mCurrent, mCmdClock, mBufferBusy, mPipeBusy, mTmemBusy;
	public bool mSource; // 0 = RDRAM, 1 = DMEM
	public bool mFreeze, mCrashed, mFlush, mStartValid, mEndValid, mStartGclk;
	public bool mReady = true;

	// struct IO (DPS)
	bool mBistCheck, mBistGo, mBistDone;
	uint32 mBistFail;
	bool mTestEnable;
	uint32 mTestAddress;
	uint32[4] mTestData; // ares: data[...] indexed by address & 127 / 4 columns; only the low 7 bits of the address select

	public int64 mCommandsSeen;
	public int64 mSyncFullSeen;
	public int64 mRenderMicros;   // accumulated time spent in Render() (diagnostics)

	// command queue (vulkan.cpp: queueSize / queueOffset, 0x8000 commands)
	const uint32 QueueCap = 0x8000;
	uint32* mQueue;
	uint32 mQueueSize, mQueueOffset;

	public RdpRenderer mRenderer;

	public this(N64System sys)
	{
		mSys = sys;
		mQueue = new uint32[QueueCap * 2]*;
		mRenderer = new RdpRenderer();
	}

	public ~this()
	{
		delete mQueue;
		delete mRenderer;
	}

	public void Step(uint32 clocks) { mClock += clocks; }

	public void Power()
	{
		mClock = 0;
		mStart = mEnd = mCurrent = mCmdClock = mBufferBusy = mPipeBusy = mTmemBusy = 0;
		mSource = mFreeze = mCrashed = mFlush = mStartValid = mEndValid = mStartGclk = false;
		mReady = true;
		mBistCheck = mBistGo = mBistDone = false;
		mBistFail = 0;
		mTestEnable = false;
		mTestAddress = 0;
		for (int i < 4) mTestData[i] = 0;
		mQueueSize = 0;
		mQueueOffset = 0;
		mRenderer.Reset();
		mRenderMicros = 0;

		// optional GPU RDP: N64_GPU=1 renders on the GPU, N64_GPU=2 renders on both and reports differences
		mRenderer.DisableGpu();
		mGpuRetries = 0;
		// window mode: GPU by default; N64_GPU=0 turns it off, N64_GPU=2 is the compare mode, F3 toggles at run time
		int32 gpuMode = RdpRenderer.sGpuDefault ? 1 : 0;
		String gpuEnv = scope .();
		if (Environment.GetEnvironmentVariable("N64_GPU", gpuEnv) case .Ok)
			gpuMode = gpuEnv == "0" ? 0 : (gpuEnv == "2" ? 2 : 1);
		if (!sUpscaleEnvRead)
		{
			sUpscaleEnvRead = true;
			String upEnv = scope .();
			if (Environment.GetEnvironmentVariable("N64_UPSCALE", upEnv) case .Ok)
				RdpRenderer.sUpscale = upEnv == "2" ? 2 : (upEnv == "4" ? 4 : 1);
		}
		if (gpuMode != 0) EnableGpu(gpuMode);
	}

	void EnableGpu(int32 mode)
	{
		let ram = mSys.mRdram;
		if (ram.Data != null)
			mRenderer.EnableGpu(ram.Data, ram.HiddenData, ram.mSize, mode);
	}

	// Called once per frame by the host (never from the CPU fiber): a GPU renderer that failed at run time (typically
	// VK_ERROR_DEVICE_LOST) is recreated, a few times per session; the CPU renderer covers the frames in between.
	int32 mGpuRetries;
	static bool sUpscaleEnvRead;
	public void GpuMaintain()
	{
		let g = mRenderer.mGpu;
		if (g == null || g.mReady || mRenderer.mGpuCompare || mGpuRetries >= 5) return;
		mGpuRetries++;
		RdpGpu.Log(scope $"GPU RDP: restarting the GPU renderer (attempt {mGpuRetries} of 5)");
		EnableGpu(1);
	}

	// F3: switch between the GPU and the CPU renderer
	public void ToggleGpu()
	{
		if (mRenderer.mGpu != null)
		{
			mRenderer.mGpu.FlushQueues();
			mRenderer.mGpu.ResolvePending();
			mRenderer.DisableGpu();
			Console.WriteLine("RDP: CPU renderer");
		}
		else
			EnableGpu(1);
		Console.Out.Flush();
	}

	// internal resolution multiplier of the GPU renderer that is running right now (1 = no upscaling)
	public int32 GpuScale => mRenderer.mGpu != null ? mRenderer.mGpu.Scale : 1;

	// F7: cycle the GPU renderer's internal resolution 1x -> 2x -> 4x -> 1x (the GPU renderer is recreated). Returns the factor that is
	// requested, or 0 when the GPU renderer is not running (the CPU renderer has no upscaling).
	public int32 CycleUpscale()
	{
		if (mRenderer.mGpu == null || mRenderer.mGpuCompare) return 0;
		int32 next = RdpRenderer.sUpscale == 1 ? 2 : (RdpRenderer.sUpscale == 2 ? 4 : 1);
		RdpRenderer.sUpscale = next;
		mRenderer.mGpu.FlushQueues();
		mRenderer.mGpu.ResolvePending();
		EnableGpu(1);
		return next;
	}

	// a CPU-side reader (RSP DMA) is about to read RDRAM at addr: finish GPU batches that are still writing there
	public void GpuBeforeRamRead(uint32 addr, uint32 window)
	{
		let g = mRenderer.mGpu;
		if (g != null) g.ResolveIfReadTouchesPending(addr, window);
	}

	// the VI is about to read RDRAM: finish pending GPU work
	public void GpuFlush()
	{
		if (mRenderer.mGpu != null) { mRenderer.mGpu.FlushQueues(); mRenderer.mGpu.ResolvePending(); }
	}

	public void Main()
	{
		const uint32 clocks = N64System.Frequency;
		while (mClock < 0)
		{
			Step(clocks);
			mCmdClock = (mCmdClock + clocks / 3) & 0xff'ffff;
		}
	}

	// io.cpp: DPC registers (0x04100000)
	public uint32 ReadWord(uint32 addressIn, bool fromRsp = false)
	{
		let address = (addressIn & 0x1f) >> 2;
		uint32 data = 0;

		switch (address)
		{
		case 0: data = mStart & 0xff'ffff; mSys.mCpu.ForceSynchronize();   // DPC_START
		case 1: data = mEnd & 0xff'ffff; mSys.mCpu.ForceSynchronize();     // DPC_END
		case 2: data = mCurrent & 0xff'ffff; mSys.mCpu.ForceSynchronize(); // DPC_CURRENT
		case 3: // DPC_STATUS
			if (mSource) data |= 1 << 0;
			if (mFreeze || mCrashed) data |= 1 << 1;
			if (mFlush) data |= 1 << 2;
			if (mStartGclk) data |= 1 << 3;
			if (mTmemBusy > 0) data |= 1 << 4;
			if (mPipeBusy > 0) data |= 1 << 5;
			if (mBufferBusy > 0) data |= 1 << 6;
			if (mReady) data |= 1 << 7;
			if (mEndValid) data |= 1 << 9;
			if (mStartValid) data |= 1 << 10;
			mSys.mCpu.ForceSynchronize();
		case 4: // DPC_CLOCK
			// ares: command.clock - (Thread::clock - thread.clock) / 3, thread = the reader (CPU or RSP)
			data = (uint32)(mCmdClock - (uint32)((mClock - (fromRsp ? mSys.mRsp.mClock : mSys.mCpu.Clock)) / 3)) & 0xff'ffff;
			// Workaround (not in ares): OoT's RSP boot ucode reads this and, when the low 7 bits are 0, issues a stray
			// 8-byte DMA write to RDRAM[clock >> 2] with leftover registers, corrupting the game's memory. Real hardware
			// never shows that (the counter only runs while the RDP is busy), so never hand the RSP such a value.
			if (fromRsp && (data & 0x7f) == 0) data |= 1;
			mSys.mCpu.ForceSynchronize();
		case 5: data = mBufferBusy & 0xff'ffff; mSys.mCpu.ForceSynchronize(); // DPC_BUSY
		case 6: data = mPipeBusy & 0xff'ffff; mSys.mCpu.ForceSynchronize();   // DPC_PIPE_BUSY
		case 7: data = mTmemBusy & 0xff'ffff; mSys.mCpu.ForceSynchronize();   // DPC_TMEM_BUSY (ares compares `data == 7` by mistake)
		}
		return data;
	}

	static bool Bit(uint32 v, int n) => ((v >> n) & 1) != 0;

	public void WriteWord(uint32 addressIn, uint32 data, bool fromRsp = false)
	{
		let address = (addressIn & 0x1f) >> 2;

		switch (address)
		{
		case 0: // DPC_START
			if (!mStartValid) mStart = (data & 0xff'ffff) & ~7U;
			mStartValid = true;
		case 1: // DPC_END
			mEnd = (data & 0xff'ffff) & ~7U;
			if (mStartValid)
			{
				mCurrent = mStart;
				mStartValid = false;
			}
			FlushCommands();
			mSys.mCpu.ForceSynchronize();
		case 3: // DPC_STATUS
			if (Bit(data, 0)) mSource = false;
			if (Bit(data, 1)) mSource = true;
			if (Bit(data, 2)) { mFreeze = false; FlushCommands(); }
			if (Bit(data, 3)) mFreeze = true;
			if (Bit(data, 4)) mFlush = false;
			if (Bit(data, 5)) mFlush = true;
			if (Bit(data, 6) && !mCrashed) mTmemBusy = 0;
			if (Bit(data, 7) && !mCrashed) mPipeBusy = 0;
			if (Bit(data, 8) && !mCrashed) mBufferBusy = 0;
			if (Bit(data, 9)) mCmdClock = (uint32)((mClock - (fromRsp ? mSys.mRsp.mClock : mSys.mCpu.Clock)) / 3) & 0xff'ffff;
		}
	}

	// DPS registers (0x04200000)
	public uint32 IoReadWord(uint32 addressIn)
	{
		let address = (addressIn & 0xfffff) >> 2;
		uint32 data = 0;

		if (address == 0)
		{
			// DPS_TBIST
			if (mBistCheck) data |= 1;
			if (mBistGo) data |= 2;
			if (mBistDone) data |= 4;
			data |= (mBistFail & 0xff) << 3;
		}
		if (address == 1)
		{
			// DPS_TEST_MODE
			if (mTestEnable) data |= 1;
		}
		if (address == 2)
		{
			// DPS_BUFTEST_ADDR
			data = mTestAddress & 0x7f;
		}
		if (address == 3)
		{
			// DPS_BUFTEST_DATA
			data = mTestData[mTestAddress & 3];
		}
		return data;
	}

	public void IoWriteWord(uint32 addressIn, uint32 data)
	{
		let address = (addressIn & 0xfffff) >> 2;

		if (address == 0)
		{
			// DPS_TBIST
			mBistCheck = Bit(data, 0);
			mBistGo = Bit(data, 1);
			if (Bit(data, 2)) mBistDone = false;
		}
		if (address == 1)
		{
			// DPS_TEST_MODE
			mTestEnable = Bit(data, 0);
		}
		if (address == 2)
		{
			// DPS_BUFTEST_ADDR
			mTestAddress = data & 0x7f;
		}
		if (address == 3)
		{
			// DPS_BUFTEST_DATA
			uint32 value = data;
			uint32 column = mTestAddress % 4;

			if (column == 2)
				value &= 0xFF;
			else if (column == 3)
				value = 0;

			mTestData[column] = value;
		}
	}

	// io.cpp: flushCommands()
	void FlushCommands()
	{
		if (mFreeze || mCrashed) return;
		if (mEnd <= mCurrent) return;
		mBufferBusy = 1;
		mPipeBusy = 1;
		mStartGclk = true;
		if (mEnd > mCurrent)
		{
			Render();
		}
		mBufferBusy = 0;
		mReady = true;
	}

	uint32 FetchWord(uint32 address)
	{
		if (mSource) return mSys.mRsp.DmemWord(address);
		return (uint32)mSys.mRdram.Read(Sz.Word, address, .DP_DMA);
	}

	// vulkan.cpp: Vulkan::render(). The command list is copied into a queue (a command split across DPC_END updates
	// stays queued until the rest arrives) and complete commands are executed by the ParaLLEl-RDP port (RdpRenderer).
	void Render()
	{
		let sw = Internal.GetTickCountMicro();
		let ram = mSys.mRdram;
		mRenderer.SetRdram(ram.Data, ram.HiddenData, ram.mSize);

		uint32 current = mCurrent & ~7U;
		uint32 end = mEnd & ~7U;
		if (current >= end) return;
		uint32 length = (end - current) / 8;
		if (mQueueSize + length >= QueueCap) return;

		uint32* buffer = mQueue;
		for (uint32 n = 0; n < length; n++)
		{
			buffer[mQueueSize * 2 + 0] = FetchWord(current); current += 4;
			buffer[mQueueSize * 2 + 1] = FetchWord(current); current += 4;
			mQueueSize++;
		}

		while (mQueueOffset < mQueueSize)
		{
			uint32 op = buffer[mQueueOffset * 2];
			uint32 code = op >> 24 & 63;
			uint32 len = RdpRenderer.sCommandLength[(int)code];

			if (mQueueOffset + len > mQueueSize)
			{
				// partial command, keep data around for next processing call
				mStart = mCurrent = mEnd;
				mRenderMicros += Internal.GetTickCountMicro() - sw;
				return;
			}

			mCommandsSeen++;
			if (code >= 8)
				mRenderer.Execute(buffer + mQueueOffset * 2, code);

			if (code == 0x29)
			{
				// syncFull()
				mSyncFullSeen++;
				if (!mCrashed)
				{
					mSys.mMi.Raise(.DP);
					mBufferBusy = 0;
					mPipeBusy = 0;
				}
				mStartGclk = false;
			}

			mQueueOffset += len;
		}

		mQueueOffset = 0;
		mQueueSize = 0;
		mCurrent = mEnd;
		let gpu = mRenderer.mGpu;
		if (gpu != null) gpu.Kick();
		mRenderMicros += Internal.GetTickCountMicro() - sw;
	}
}
