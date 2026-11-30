// GPU backend of the RDP: batches primitives and TMEM uploads the way ParaLLEl-RDP's renderer does (rdp_renderer.cpp, MIT,
// Copyright (c) 2020 Themaister, see ../../LICENSE-parallel-rdp.txt) and runs the precompiled ParaLLEl compute shaders (ubershader mode:
// tmem_update, span_setup, tile_binning_combined, ubershader) through the minimal Vulkan wrapper in src/Vk.
//
// Differences from ParaLLEl: single threaded, synchronous (every flush waits on a fence), RDRAM coherency by plain copies
// (the whole RDRAM + hidden RDRAM are uploaded before a flush, the colour/depth framebuffer ranges are copied back), no upscaling.
// Command decoding and state tracking stay in RdpRenderer (the CPU port), this class only receives the finished primitives.
using System;
using System.IO;
using System.Collections;
using System.Threading;
using BeefEmu.Vk;

namespace BeefEmu.N64;

// ---- GPU side structures (rdp_data_structures.hpp; sizes are checked by GpuRdp.CheckLayouts) ----
[CRepr] struct GpuTri
{
	public int32 xh, xm, xl;
	public int16 yh, ym;
	public int32 dxhdy, dxmdy, dxldy;
	public int16 yl;
	public uint8 flags;
	public uint8 tile;
}

[CRepr] struct GpuAttr { public int32[32] v; }

[CRepr] struct GpuDerived
{
	public uint8[16] c0, c1; // ConstantCombinerInputs: muladd[4], mulsub[4], mul[4], add[4]
	public uint8[4] fog, blend;
	public uint32 fillColor;
	public uint16 dz;
	public uint8 dzCompressed, minLod;
	public int16[4] convert;
}

[CRepr] struct GpuScissor { public uint32 xlo, ylo, xhi, yhi; }

[CRepr] struct GpuStatic
{
	public uint8[8] comb0, comb1; // rgb{muladd,mulsub,mul,add}, alpha{muladd,mulsub,mul,add}
	public uint32 flags, dither, texSize, texFmt;
}

[CRepr] struct GpuDepthBlend
{
	public uint8[4] blend0, blend1; // 1a, 1b, 2a, 2b
	public uint32 flags;
	public uint8 coverageMode, zMode;
	public uint8[2] pad;
}

[CRepr] struct GpuIndices
{
	public uint8 staticIndex, depthBlendIndex, tileInstanceIndex;
	public uint8[5] pad;
	public uint8[8] tileIndices;
}

[CRepr] struct GpuTile
{
	public uint32 slo, shi, tlo, thi;
	public uint32 offset, stride;
	public uint8 fmt, size, palette, maskS, shiftS, maskT, shiftT, flags;
}

[CRepr] struct GpuSpanOffsets { public int32 offset, ylo, yhi, pad; }
[CRepr] struct GpuJob { public uint16 primitiveIndex, baseY, maxY, pad; }

[CRepr] struct GpuUpload
{
	public int32 width, height;
	public float minTMod, maxTMod;
	public int32 vramAddr, vramWidth, vramSize, vramEffectiveWidth;
	public int32 tmemOffset, tmemStrideWords, tmemSize, tmemFmt;
	public int32 mode;
	public float invTmemStrideWords;
	public int32 dxt, padding;
}

[CRepr] struct GpuFbInfo { public uint32 dxShift, dxMask, fbSize, basePrimitiveIndex; }

// push constants of the GPU video interface (tools/vi.comp); 112 bytes
[CRepr] public struct ViParams
{
	public int32 pitch, fbOff, flags, l;
	public int32 w, h, rw, aw;
	public int32 outCols, rows, dx0, dy0;
	public int32 hscanStart, vscanStart, hiW, hstart;
	public int32 vstart, field, pad0, pad1;
	public uint32 xsub, xscale, ysub, yscale;
	public uint32 frame, pad2, pad3, pad4;
}

// dedupe cache with memcmp semantics (StateCache in rdp_data_structures.hpp)
class GpuStateCache<T> where T : struct
{
	public T* mElems;
	public int mCount;
	int mCap;
	int mCached = -1;

	public this(int cap) { mCap = cap; mElems = new T[cap]*; }
	public ~this() { delete mElems; }

	static bool Same(T* a, T* b)
	{
		uint8* pa = (uint8*)a;
		uint8* pb = (uint8*)b;
		for (int i < sizeof(T)) if (pa[i] != pb[i]) return false;
		return true;
	}

	public int Add(T t)
	{
		var t;
		if (mCached >= 0 && Same(&mElems[mCached], &t)) return mCached;
		for (int i = mCount - 1; i >= 0; i--)
		{
			if (Same(&mElems[i], &t)) { mCached = i; return i; }
		}
		mElems[mCount] = t;
		mCached = mCount;
		return mCount++;
	}

	public bool Full => mCount == mCap;
	public void Reset() { mCount = 0; mCached = -1; }
}

class GpuStream<T> where T : struct
{
	public T* mElems;
	public int mCount;
	int mCap;

	public this(int cap) { mCap = cap; mElems = new T[cap]*; }
	public ~this() { delete mElems; }
	public void Add(T t) { mElems[mCount++] = t; }
	public bool Full => mCount == mCap;
	public void Reset() { mCount = 0; }
}

class RdpGpu
{
	// Limits (rdp_data_structures.hpp)
	const int MaxPrimitives = 256;
	const int MaxStaticStates = 64;
	const int MaxDepthBlendStates = 64;
	const int MaxTileInfoStates = 256;
	const int MaxTmemInstances = 256;
	const int MaxSpanSetups = 32 * 1024;
	const int MaxWidth = 1024, MaxHeight = 1024;
	const int Workgroup = 64;

	// shader bank offsets (words) / sizes (bytes) in parallel-rdp.spv (shaders/slangmosh.hpp)
	const int TmemUpdateOff = 0, TmemUpdateBytes = 29448;
	const int SpanSetupOff = 7362, SpanSetupBytes = 21624;
	const int BinningOff = 24472, BinningBytes = 19528;       // tile_binning_combined: SUBGROUP=0 UBERSHADER=1 SMALL_TYPES=0
	const int UberOff = 55934, UberBytes = 206752;            // ubershader: SUBGROUP=0 SMALL_TYPES=0
	const int PostOff = 426421, PostBytes = 4756;             // update_upscaled_domain_post
	const int PreOff = 427610, PreBytes = 9368;               // update_upscaled_domain_pre
	public const int ScanMax = 1572864;                          // largest range of the upscaled framebuffer read back for the VI scan-out (640x480 at 32 bit + the filters' borders)

	VkContext mCtx;
	public bool mReady;
	public bool mCompare;
	public String mError = new .() ~ delete _;

	uint8* mHostRam;
	uint8* mHostHidden;
	uint32 mRamSize;
	uint8* mSnapRam, mSnapHidden; // compare mode: RDRAM state before the first item of the current batch
	bool mSnapValid;

	// persistent GPU buffers
	VkBuffer mRdram, mHidden, mTmem, mTmemInstances, mTmemInstB, mSpanSetups, mBinning, mBinningCoarse, mLut, mBUploads;
	VkHandle mLutView;

	// One slot per batch in flight: its own stream buffers, TMEM snapshots, descriptor sets, command buffer and fence.
	// The scratch buffers (span setups, binning) stay shared: the batches run in submission order, separated by a barrier.
	const int Slots = VkContext.MaxSlots;
	class GpuSlot
	{
		public VkBuffer tri, attr, derived, scissor, stat, depthBlend, tile, indices, spanOff, jobs, fbInfo, inst;
		public VkHandle jobsView;
		public VkHandle sSpan0, sSpan1, sBin0, sUber0, sUber1, sUber2;
		public VkHandle sUberUp0; // ubershader set 0 of the upscaled pass: the multisampled RDRAM / hidden RDRAM instead of the real ones
		public bool busy;
		public uint32 colorAddr, colorBytes, depthAddr, depthBytes;
		public bool depthWrite;
	}
	GpuSlot[Slots] mSlots;
	int mCur;        // the slot the batch under construction will use
	int mBusy;       // submitted batches that have not been retired (the oldest is mCur - mBusy, modulo Slots)
	bool mSlotHeld;  // the build slot is known to be free (its previous batch retired)
	public bool mZeroCopy; // the GPU works directly on the emulator's RDRAM (VK_EXT_external_memory_host)
	bool mSyncAtFull;      // N64_GPU_SYNCFULL=1: wait for the GPU at every Sync_Full again (diagnostic)
	public bool ResolveAtSyncFull => !mZeroCopy || mSyncAtFull;

	// descriptor machinery
	VkHandle mPool;
	VkHandle mLTmem0, mLTmem1, mLSpan0, mLSpan1, mLBin0, mLUber0, mLUber1, mLUber2;
	VkHandle mSTmem0, mSTmem1;
	VkHandle mModTmem, mModSpan, mModBin, mModUber;
	VkPipe mPipeTmem, mPipeSpan, mPipeBin;
	VkPipe[10] mPipeUber; // by fmt * 2 + alias

	// ---- internal upscaling (ParaLLEl "upscaled domain"): F x F samples per pixel kept next to the real 1x RDRAM ----
	int32 mScale = 1;          // F (1 = off, 2, 4)
	int32 mScaleLog2;
	VkBuffer mUpRdram, mUpHidden, mRef, mScanout, mScanoutH; // multisampled RDRAM (F*F planes), its hidden RDRAM, reference copy of the real RDRAM, VI read-back
	VkHandle mLDom, mSDom, mModPre, mModPost;
	// GPU video interface (compute version of ViFilter.bf, shader dist/shaders/vi.spv built from tools/vi.comp)
	VkBuffer mViRaw, mViAa, mViDv, mViOut, mViRead, mViGamma;
	VkHandle mLVi, mSVi, mModVi;
	VkPipe[4] mPipeVi;
	public bool HasVi;
	ViParams mViP;
	bool mViClear;
	int32 mViRows;
	uint32* mViDst;
	String mShaderDir = new .() ~ delete _;
	VkPipe mPipeSpanUp, mPipeBinUp;
	VkPipe[10] mPipeUberUp;      // by fmt * 2 + alias
	VkPipe[6] mPipePre, mPipePost; // by pixel size log2 * 2 + alias
	public int32 Scale => (mReady && !mCompare) ? mScale : 1;
	uint32 mScanAddr;
	int32 mScanLog2;
	public uint32 mScanStride; // bytes between two planes in the read-back buffer
	public uint32 mScanBase;   // RDRAM address of byte 0 of every plane
	public uint32 mScanBytes;   // bytes of every colour plane in the read-back buffer
	public uint32 mScanHiddenStride; // bytes between two hidden-RDRAM planes
	bool mScanHidden;
	uint32* mBank;
	int mBankWords;

	// stream caches
	GpuStateCache<GpuStatic> mStaticCache = new .(MaxStaticStates) ~ delete _;
	GpuStateCache<GpuDepthBlend> mDepthBlendCache = new .(MaxDepthBlendStates) ~ delete _;
	GpuStateCache<GpuTile> mTileCache = new .(MaxTileInfoStates) ~ delete _;
	GpuStream<GpuTri> mTri = new .(MaxPrimitives) ~ delete _;
	GpuStream<GpuAttr> mAttr = new .(MaxPrimitives) ~ delete _;
	GpuStream<GpuDerived> mDerived = new .(MaxPrimitives) ~ delete _;
	GpuStream<GpuScissor> mScissor = new .(MaxPrimitives) ~ delete _;
	GpuStream<GpuIndices> mIndices = new .(MaxPrimitives) ~ delete _;
	GpuStream<GpuSpanOffsets> mSpanOff = new .(MaxPrimitives) ~ delete _;
	GpuStream<GpuJob> mJobs = new .(MaxSpanSetups) ~ delete _;
	GpuUpload* mUploads;
	int mUploadCount;

	// framebuffer state (Renderer::fb)
	uint32 mFbAddr, mFbWidth, mFbDepthAddr, mFbDeducedHeight;
	int32 mFbFmt = RdpC.FbI8;
	bool mColorWritePending, mDepthWritePending;
	uint32 mBasePrimitiveIndex;
	bool mFirstSubmit = true;

	// statistics
	public int64 mFlushes, mPrims, mCompared, mMismatch, mUploadsTotal, mGpuMicros;
	int mReportsLeft = 12;

	// All Vulkan calls after Init run on this worker thread: the emulated CPU runs on a 1 MiB fiber stack, which is too small for
	// driver internals (pipeline compilation). The fiber blocks while the worker executes a flush.
	System.Threading.Thread mWorker;
	WaitEvent mJobEvt = new .() ~ delete _;
	WaitEvent mDoneEvt = new .() ~ delete _;
	bool mQuit;
	bool mSplit; // N64_GPU_SPLIT=1: two submits per flush (a failure then names the phase)
	bool mJobOk;

	void WorkerMain()
	{
		while (true)
		{
			mJobEvt.WaitFor();
			if (mQuit) return;
			switch (mJobKind)
			{
			case 0: mJobOk = ExecuteImpl();
			case 2: mJobOk = RetireUntilFree();
			case 3: mJobOk = ScanoutImpl();
			case 4: mJobOk = ViImpl();
			default: mJobOk = ResolveImpl();
			}
			mDoneEvt.Set();
		}
	}

	int32 mJobKind; // 0 = ExecuteImpl, 1 = ResolveImpl (retire everything), 2 = RetireUntilFree (the build slot), 3 = ScanoutImpl

	bool Execute() => RunJob(0);

	bool RunJob(int32 kind)
	{
		if (mWorker == null)
		{
			mWorker = new System.Threading.Thread(new => WorkerMain, 32 * 1024 * 1024);
			mWorker.Start(false);
		}
		mJobKind = kind;
		mJobEvt.Set();
		mDoneEvt.WaitFor();
		return mJobOk;
	}

	public this()
	{
		mUploads = new GpuUpload[MaxTmemInstances]*;
	}

	public ~this()
	{
		if (mWorker != null)
		{
			mQuit = true;
			mJobEvt.Set();
			mWorker.Join();
			delete mWorker;
		}
		delete mUploads;
		for (var s in ref mSlots) { delete s; s = null; }
		if (mBank != null) Internal.StdFree(mBank);
		if (mSnapRam != null) Internal.StdFree(mSnapRam);
		if (mSnapHidden != null) Internal.StdFree(mSnapHidden);
		if (mCtx != null) { mCtx.Destroy(); delete mCtx; }
	}

	// ------------------------------------------------------------------------------------------------------------
	// initialisation
	// ------------------------------------------------------------------------------------------------------------
	// Diagnostics go to the console only (no log file is written next to the executable).
	public static void Log(StringView s)
	{
		Console.WriteLine(s);
		Console.Out.Flush();
	}

	bool Fail(StringView what)
	{
		mError.Clear();
		mError.Append(what);
		if (mCtx != null && !mCtx.Error.IsEmpty) { mError.Append(": "); mError.Append(mCtx.Error); }
		Log(scope $"GPU RDP error: {mError}");
		mReady = false;
		return false;
	}

	// one line describing the batch that is being flushed
	void DescribeBatch(String s)
	{
		s.AppendF("flush #{}: {} prims, {} tmem uploads, {} jobs, {} static / {} depth-blend / {} tile states, fb {:X6} {}x{} fmt {} depth {:X6}",
			mFlushes, mTri.mCount, mUploadCount, mJobs.mCount, mStaticCache.mCount, mDepthBlendCache.mCount, mTileCache.mCount,
			mFbAddr, mFbWidth, mFbDeducedHeight, mFbFmt, mFbDepthAddr);
	}

	static bool LoadBank(String path, out uint32* bank, out int words)
	{
		bank = null;
		words = 0;
		var data = scope List<uint8>();
		if (File.ReadAll(path, data) case .Err) return false;
		if (data.Count < 1000 || (data.Count & 3) != 0) return false;
		bank = (uint32*)Internal.StdMalloc(data.Count);
		Internal.MemCpy(bank, data.Ptr, data.Count);
		words = data.Count / 4;
		return true;
	}

	public bool Init(uint8* hostRam, uint8* hostHidden, uint32 ramSize, bool compare, int32 scale = 1)
	{
		String layoutErr = scope .();
		if (!CheckLayouts(layoutErr))
		{
			mError.AppendF("GPU structure size mismatch: {}", layoutErr);
			return false;
		}
		mHostRam = hostRam;
		mHostHidden = hostHidden;
		mRamSize = ramSize;
		mCompare = compare;
		mScale = (compare || (scale != 2 && scale != 4)) ? 1 : scale; // compare mode stays 1x
		String splitEnv = scope .();
		mSplit = Environment.GetEnvironmentVariable("N64_GPU_SPLIT", splitEnv) case .Ok;

		String exe = scope .();
		Environment.GetExecutableFilePath(exe);
		String dir = scope .();
		Path.GetDirectoryPath(exe, dir);
		mShaderDir.Set(dir);
		String bankPath = scope .();
		Path.InternalCombine(bankPath, dir, "shaders/parallel-rdp.spv");
		if (!LoadBank(bankPath, out mBank, out mBankWords))
		{
			mError.AppendF("shader bank not found: {}", bankPath);
			return false;
		}
		if (UberOff * 4 + UberBytes > mBankWords * 4)
		{
			mError.Append("shader bank is too small (wrong parallel-rdp.spv?)");
			return false;
		}
		if (mScale > 1 && (PreOff * 4 + PreBytes > mBankWords * 4 || PostOff * 4 + PostBytes > mBankWords * 4))
		{
			Log("GPU RDP: the shader bank has no upscaling shaders, staying at 1x");
			mScale = 1;
		}

		String traceEnv = scope .();
		if (Environment.GetEnvironmentVariable("N64_GPU_TRACE", traceEnv) case .Ok) VkContext.StepLog = => TraceStep;
		mCtx = new VkContext();
		if (!mCtx.Init())
		{
			mError.AppendF("Vulkan init: {}", mCtx.Error);
			return false;
		}
		String why = scope .();
		let di = mCtx.PickDevice(why);
		if (di == null) return Fail("no usable Vulkan device");
		if (!mCtx.CreateDevice(di)) return Fail("vkCreateDevice");
		Log(scope $"GPU RDP: using {di.name}");
		// the multisampled RDRAM (F*F copies of RDRAM) is bound as one storage buffer: it has to fit maxStorageBufferRange
		while (mScale > 1 && (uint64)mRamSize * (uint64)(mScale * mScale) > (uint64)di.props.limits.maxStorageBufferRange)
		{
			Log(scope $"GPU RDP: {mScale}x needs a {(uint64)mRamSize * (uint64)(mScale * mScale) / 1048576} MB storage buffer, this GPU allows {di.props.limits.maxStorageBufferRange / 1048576} MB: trying {mScale / 2}x");
			mScale /= 2;
		}
		mScaleLog2 = mScale == 4 ? 2 : (mScale == 2 ? 1 : 0);
		Console.Out.Flush();

		// Zero copy: let the GPU read and write the emulator's own RDRAM. On discrete GPUs that would run over PCIe, so the
		// copy path stays the default there (N64_GPU_ZEROCOPY=1 forces it, N64_GPU_COPY=1 forbids it).
		String zcEnv = scope .();
		bool forceCopy = Environment.GetEnvironmentVariable("N64_GPU_COPY", zcEnv) case .Ok;
		bool forceZero = Environment.GetEnvironmentVariable("N64_GPU_ZEROCOPY", zcEnv) case .Ok;
		bool integrated = di.props.deviceType == 1;
		mZeroCopy = !forceCopy && !compare && !mSplit && mCtx.CanImportHost && (integrated || forceZero);
		mSyncAtFull = Environment.GetEnvironmentVariable("N64_GPU_SYNCFULL", zcEnv) case .Ok;

		if (!CreateBuffers()) return false;
		if (!CreateLayoutsAndPipelines()) return false;
		if (!InitialClear()) return false;
		if (mScale > 1) Log(scope $"GPU RDP: internal resolution {mScale}x (upscaled framebuffer {mUpRdram.size / 1048576} MB, scan-out read-back {mScanout.size / 1048576} MB)");
		mReady = true;
		return true;
	}

	bool CreateBuffers()
	{
		let c = mCtx;
		uint32 st = VkConst.BUF_STORAGE;
		if (mZeroCopy)
		{
			mRdram = c.CreateImportedBuffer(mHostRam, mRamSize, st, "rdram");
			if (mRdram != null) mHidden = c.CreateImportedBuffer(mHostHidden, mRamSize / 2, st, "hidden-rdram");
			if (mRdram == null || mHidden == null)
			{
				Log(scope $"GPU RDP: zero-copy RDRAM unavailable ({c.Error}), using the copy path");
				if (mRdram != null) c.DestroyBuffer(mRdram);
				mRdram = null;
				mHidden = null;
				mZeroCopy = false;
			}
			else Log("GPU RDP: zero-copy RDRAM (the GPU works directly on the emulator's memory)");
		}
		if (!mZeroCopy)
		{
			mRdram = c.CreateBuffer(mRamSize, st | VkConst.BUF_TRANSFER_SRC | VkConst.BUF_TRANSFER_DST, .Readback, "rdram");
			mHidden = c.CreateBuffer(mRamSize / 2, st | VkConst.BUF_TRANSFER_SRC | VkConst.BUF_TRANSFER_DST, .Readback, "hidden-rdram");
		}
		mTmem = c.CreateBuffer(0x1000, st | VkConst.BUF_TRANSFER_DST, .Device, "tmem");
		mTmemInstances = c.CreateBuffer((uint64)MaxTmemInstances * 0x1000, st, .Upload, "tmem-instances"); // written by the CPU (TMEM snapshots)
		mTmemInstB = c.CreateBuffer((uint64)MaxTmemInstances * 0x1000, st, .Upload, "tmem-instances-b"); // the CPU fills one while the GPU may still read the other
		mSpanSetups = c.CreateBuffer((uint64)MaxSpanSetups * 64 * (uint64)mScale, st | VkConst.BUF_TRANSFER_DST, .Device, "span-setups");
		uint64 binBytes = 4UL * (MaxPrimitives / 32) * (MaxWidth / 8) * (MaxHeight / 8) * (uint64)(mScale * mScale);
		mBinning = c.CreateBuffer(binBytes, st | VkConst.BUF_TRANSFER_DST, .Device, "tile-binning");
		mBinningCoarse = c.CreateBuffer(4UL * (MaxWidth / 8) * (MaxHeight / 8) * (uint64)(mScale * mScale), st | VkConst.BUF_TRANSFER_DST, .Device, "tile-binning-coarse");
		mLut = c.CreateBuffer(32768, VkConst.BUF_UNIFORM_TEXEL, .Upload, "blender-lut");
		mBUploads = c.CreateBuffer(64UL * MaxTmemInstances, VkConst.BUF_UNIFORM, .Upload, "upload-infos");

		if (mRdram == null || mHidden == null || mTmem == null || mTmemInstances == null || mTmemInstB == null || mSpanSetups == null || mBinning == null ||
			mBinningCoarse == null || mLut == null || mBUploads == null)
			return Fail("buffer creation");

		if (mScale > 1) CreateUpscaleBuffers();

		for (int i < Slots)
		{
			let s = new GpuSlot();
			mSlots[i] = s;
			s.tri = c.CreateBuffer(32UL * MaxPrimitives, st, .Upload, "triangle-setup");
			s.attr = c.CreateBuffer(128UL * MaxPrimitives, st, .Upload, "attribute-setup");
			s.derived = c.CreateBuffer(56UL * MaxPrimitives, st, .Upload, "derived-setup");
			s.scissor = c.CreateBuffer(16UL * MaxPrimitives, st, .Upload, "scissor-state");
			s.stat = c.CreateBuffer(32UL * MaxStaticStates, st, .Upload, "static-raster-state");
			s.depthBlend = c.CreateBuffer(16UL * MaxDepthBlendStates, st, .Upload, "depth-blend-state");
			s.tile = c.CreateBuffer(32UL * MaxTileInfoStates, st, .Upload, "tile-info-state");
			s.indices = c.CreateBuffer(16UL * MaxPrimitives, st, .Upload, "state-indices");
			s.spanOff = c.CreateBuffer(16UL * MaxPrimitives, st, .Upload, "span-info-offsets");
			s.jobs = c.CreateBuffer(8UL * MaxSpanSetups, st | VkConst.BUF_UNIFORM_TEXEL, .Upload, "span-info-jobs");
			s.fbInfo = c.CreateBuffer(16, VkConst.BUF_UNIFORM, .Upload, "global-fb-info");
			// TMEM snapshots written by the CPU while earlier batches may still be running on the GPU
			s.inst = i == 0 ? mTmemInstances : (i == 1 ? mTmemInstB : c.CreateBuffer((uint64)MaxTmemInstances * 0x1000, st, .Upload, "tmem-instances-n"));
			if (s.tri == null || s.attr == null || s.derived == null || s.scissor == null || s.stat == null || s.depthBlend == null ||
				s.tile == null || s.indices == null || s.spanOff == null || s.jobs == null || s.fbInfo == null || s.inst == null)
				return Fail("buffer creation (batch slot)");
			if (!c.CreateBufferView(s.jobs, VkConst.FORMAT_R16G16B16A16_UINT, out s.jobsView)) return Fail("span jobs view");
		}

		uint8[32768] lut = RdpLutData.BlenderLut;
		c.Write(mLut, &lut[0], 32768, 0);
		if (!c.CreateBufferView(mLut, VkConst.FORMAT_R8_UINT, out mLutView)) return Fail("blender LUT view");
		return true;
	}

	// The upscaled domain: F*F planes of RDRAM (plane = sub-pixel position), the matching hidden RDRAM (coverage) and a reference copy of the real
	// RDRAM that lets the "pre" pass see which words the CPU changed. Failure is not fatal: the renderer stays at 1x.
	void CreateUpscaleBuffers()
	{
		let c = mCtx;
		uint32 st = VkConst.BUF_STORAGE;
		uint64 f2 = (uint64)(mScale * mScale);
		mUpRdram = c.CreateBuffer((uint64)mRamSize * f2, st | VkConst.BUF_TRANSFER_DST | VkConst.BUF_TRANSFER_SRC, .Device, "multisampled-rdram");
		mUpHidden = c.CreateBuffer((uint64)(mRamSize / 2) * f2, st | VkConst.BUF_TRANSFER_DST, .Device, "multisampled-hidden-rdram");
		mRef = c.CreateBuffer(mRamSize, st | VkConst.BUF_TRANSFER_DST, .Device, "reference-rdram");
		mScanout = c.CreateBuffer((uint64)ScanMax * f2, VkConst.BUF_TRANSFER_DST, .Readback, "upscaled-scanout");
		mScanoutH = c.CreateBuffer((uint64)(ScanMax / 2) * f2, VkConst.BUF_TRANSFER_DST, .Readback, "upscaled-scanout-hidden");
		if (mUpRdram == null || mUpHidden == null || mRef == null || mScanout == null || mScanoutH == null)
		{
			Log(scope $"GPU RDP: the {mScale}x buffers could not be created ({c.Error}), staying at 1x");
			if (mUpRdram != null) c.DestroyBuffer(mUpRdram);
			if (mUpHidden != null) c.DestroyBuffer(mUpHidden);
			if (mRef != null) c.DestroyBuffer(mRef);
			if (mScanout != null) c.DestroyBuffer(mScanout);
			if (mScanoutH != null) c.DestroyBuffer(mScanoutH);
			mUpRdram = mUpHidden = mRef = mScanout = mScanoutH = null;
			mScale = 1;
			mScaleLog2 = 0;
		}
	}

	bool CreateLayoutsAndPipelines()
	{
		let c = mCtx;
		const uint32 S = VkConst.DESC_STORAGE_BUFFER;
		const uint32 U = VkConst.DESC_UNIFORM_BUFFER;
		const uint32 T = VkConst.DESC_UNIFORM_TEXEL_BUFFER;

		uint32[3] tmem0 = .(S, S, S);
		uint32[1] tmem1 = .(U);
		uint32[4] span0 = .(S, S, S, S);
		uint32[1] span1 = .(T);
		uint32[5] bin0 = .(S, S, S, S, S);
		uint32[3] uber0 = .(S, S, S);
		uint32[13] uber1 = .(S, S, S, S, S, S, S, S, S, S, T, S, S);
		uint32[1] uber2 = .(U);
		if (!c.CreateSetLayout(&tmem0[0], 3, out mLTmem0) || !c.CreateSetLayout(&tmem1[0], 1, out mLTmem1) ||
			!c.CreateSetLayout(&span0[0], 4, out mLSpan0) || !c.CreateSetLayout(&span1[0], 1, out mLSpan1) ||
			!c.CreateSetLayout(&bin0[0], 5, out mLBin0) || !c.CreateSetLayout(&uber0[0], 3, out mLUber0) ||
			!c.CreateSetLayout(&uber1[0], 13, out mLUber1) || !c.CreateSetLayout(&uber2[0], 1, out mLUber2))
			return Fail("descriptor set layouts");

		if (!c.CreateDescriptorPoolEx(4 + 7 * Slots, 15 + 29 * Slots, 2 + Slots, 2 * Slots + 2, out mPool)) return Fail("descriptor pool");
		if (!c.AllocateSet(mPool, mLTmem0, out mSTmem0) || !c.AllocateSet(mPool, mLTmem1, out mSTmem1)) return Fail("descriptor sets");
		for (int i < Slots)
		{
			let s = mSlots[i];
			if (!c.AllocateSet(mPool, mLSpan0, out s.sSpan0) || !c.AllocateSet(mPool, mLSpan1, out s.sSpan1) ||
				!c.AllocateSet(mPool, mLBin0, out s.sBin0) || !c.AllocateSet(mPool, mLUber0, out s.sUber0) ||
				!c.AllocateSet(mPool, mLUber1, out s.sUber1) || !c.AllocateSet(mPool, mLUber2, out s.sUber2))
				return Fail("descriptor sets (batch slot)");
		}
		if (mScale > 1)
		{
			uint32[5] dom = .(S, S, S, S, S);
			if (!c.CreateSetLayout(&dom[0], 5, out mLDom) || !c.AllocateSet(mPool, mLDom, out mSDom)) return Fail("descriptor set (upscaled domain)");
			for (int i < Slots)
				if (!c.AllocateSet(mPool, mLUber0, out mSlots[i].sUberUp0)) return Fail("descriptor set (upscaled ubershader)");
		}

		// static bindings: each slot's stream buffers and TMEM snapshots are rewritten in place once per batch
		const uint32 S_ = VkConst.DESC_STORAGE_BUFFER;
		c.WriteBinding(mSTmem0, 0, S_, mRdram, 0, mRdram.size);
		c.WriteBinding(mSTmem0, 1, S_, mTmem, 0, mTmem.size);
		c.WriteBinding(mSTmem0, 2, S_, mTmemInstances, 0, mTmemInstances.size);
		c.WriteBinding(mSTmem1, 0, U, mBUploads, 0, mBUploads.size);
		for (int i < Slots)
		{
			let s = mSlots[i];
			c.WriteBinding(s.sSpan0, 0, S_, s.tri, 0, s.tri.size);
			c.WriteBinding(s.sSpan0, 1, S_, s.attr, 0, s.attr.size);
			c.WriteBinding(s.sSpan0, 2, S_, s.scissor, 0, s.scissor.size);
			c.WriteBinding(s.sSpan0, 3, S_, mSpanSetups, 0, mSpanSetups.size);
			c.WriteTexelBuffer(s.sSpan1, 0, s.jobsView);
			c.WriteBinding(s.sBin0, 0, S_, s.tri, 0, s.tri.size);
			c.WriteBinding(s.sBin0, 1, S_, s.scissor, 0, s.scissor.size);
			c.WriteBinding(s.sBin0, 2, S_, s.indices, 0, s.indices.size);
			c.WriteBinding(s.sBin0, 3, S_, mBinning, 0, mBinning.size);
			c.WriteBinding(s.sBin0, 4, S_, mBinningCoarse, 0, mBinningCoarse.size);
			c.WriteBinding(s.sUber0, 0, S_, mRdram, 0, mRdram.size);
			c.WriteBinding(s.sUber0, 1, S_, mHidden, 0, mHidden.size);
			c.WriteBinding(s.sUber0, 2, S_, s.inst, 0, s.inst.size);
			c.WriteBinding(s.sUber1, 0, S_, s.tri, 0, s.tri.size);
			c.WriteBinding(s.sUber1, 1, S_, s.attr, 0, s.attr.size);
			c.WriteBinding(s.sUber1, 2, S_, s.derived, 0, s.derived.size);
			c.WriteBinding(s.sUber1, 3, S_, s.scissor, 0, s.scissor.size);
			c.WriteBinding(s.sUber1, 4, S_, s.stat, 0, s.stat.size);
			c.WriteBinding(s.sUber1, 5, S_, s.depthBlend, 0, s.depthBlend.size);
			c.WriteBinding(s.sUber1, 6, S_, s.indices, 0, s.indices.size);
			c.WriteBinding(s.sUber1, 7, S_, s.tile, 0, s.tile.size);
			c.WriteBinding(s.sUber1, 8, S_, mSpanSetups, 0, mSpanSetups.size);
			c.WriteBinding(s.sUber1, 9, S_, s.spanOff, 0, s.spanOff.size);
			c.WriteTexelBuffer(s.sUber1, 10, mLutView);
			c.WriteBinding(s.sUber1, 11, S_, mBinning, 0, mBinning.size);
			c.WriteBinding(s.sUber1, 12, S_, mBinningCoarse, 0, mBinningCoarse.size);
			c.WriteBinding(s.sUber2, 0, U, s.fbInfo, 0, s.fbInfo.size);
			if (mScale > 1)
			{
				// the upscaled ubershader pass: same streams, but the framebuffer lives in the multisampled RDRAM
				c.WriteBinding(s.sUberUp0, 0, S_, mUpRdram, 0, mUpRdram.size);
				c.WriteBinding(s.sUberUp0, 1, S_, mUpHidden, 0, mUpHidden.size);
				c.WriteBinding(s.sUberUp0, 2, S_, s.inst, 0, s.inst.size);
			}
		}
		if (mScale > 1)
		{
			// update_upscaled_domain_pre / post: real RDRAM, real hidden RDRAM, reference RDRAM, multisampled RDRAM, multisampled hidden RDRAM
			c.WriteBinding(mSDom, 0, S_, mRdram, 0, mRdram.size);
			c.WriteBinding(mSDom, 1, S_, mHidden, 0, mHidden.size);
			c.WriteBinding(mSDom, 2, S_, mRef, 0, mRef.size);
			c.WriteBinding(mSDom, 3, S_, mUpRdram, 0, mUpRdram.size);
			c.WriteBinding(mSDom, 4, S_, mUpHidden, 0, mUpHidden.size);
		}

		if (!c.CreateShaderModule(mBank + TmemUpdateOff, TmemUpdateBytes / 4, out mModTmem)) return Fail("shader tmem_update");
		if (!c.CreateShaderModule(mBank + SpanSetupOff, SpanSetupBytes / 4, out mModSpan)) return Fail("shader span_setup");
		// SMALL_TYPES variants (8/16-bit integer arithmetic), opt-in: ParaLLEl-RDP disables them for the proprietary Intel Windows driver
		// too, and on an Intel GPU they drew holes. N64_GPU_SMALL=1 selects them.
		int binOff = BinningOff, binBytes = BinningBytes, uberOff = UberOff, uberBytes = UberBytes;
		String smallEnv = scope .();
		bool wantSmall = Environment.GetEnvironmentVariable("N64_GPU_SMALL", smallEnv) case .Ok && smallEnv == "1";
		if (wantSmall && c.EnabledInt16 && c.EnabledInt8 && 159440 * 4 + 210548 <= mBankWords * 4)
		{
			binOff = 45949; binBytes = 19680; uberOff = 159440; uberBytes = 210548;
			Log("GPU RDP: using the 8/16-bit integer shader variants");
		}
		if (!c.CreateShaderModule(mBank + binOff, binBytes / 4, out mModBin)) return Fail("shader tile_binning_combined");
		if (!c.CreateShaderModule(mBank + uberOff, uberBytes / 4, out mModUber)) return Fail("shader ubershader");


		VkHandle[2] spanSets = .(mLSpan0, mLSpan1);
		VkSpec[2] spanSpec = .(VkSpec(0, Workgroup), VkSpec(1, 0));
		mPipeSpan = c.CreateComputePipeline(mModSpan, &spanSets[0], 2, 0, &spanSpec[0], 2, "span_setup");
		if (mPipeSpan == null) return Fail("pipeline span_setup");

		VkHandle[1] binSets = .(mLBin0);
		VkSpec[7] binSpec = .(VkSpec(0, 32), VkSpec(1, 8), VkSpec(2, 8), VkSpec(3, MaxPrimitives), VkSpec(4, MaxWidth), VkSpec(5, 0x8000), VkSpec(6, 1));
		mPipeBin = c.CreateComputePipeline(mModBin, &binSets[0], 1, 12, &binSpec[0], 7, "tile_binning_combined");
		if (mPipeBin == null) return Fail("pipeline tile_binning_combined");

		if (mScale > 1)
		{
			// the same shaders with the scale baked in (rdp_renderer.cpp: submit_span_setup_jobs / submit_tile_binning_combined with upscale = true)
			if (!c.CreateShaderModule(mBank + PreOff, PreBytes / 4, out mModPre)) return Fail("shader update_upscaled_domain_pre");
			if (!c.CreateShaderModule(mBank + PostOff, PostBytes / 4, out mModPost)) return Fail("shader update_upscaled_domain_post");
			VkSpec[2] spanSpecUp = .(VkSpec(0, (uint32)(Workgroup * mScale)), VkSpec(1, (uint32)mScaleLog2));
			mPipeSpanUp = c.CreateComputePipeline(mModSpan, &spanSets[0], 2, 0, &spanSpecUp[0], 2, "span_setup (upscaled)");
			if (mPipeSpanUp == null) return Fail("pipeline span_setup (upscaled)");
			VkSpec[7] binSpecUp = .(VkSpec(0, 32), VkSpec(1, 8), VkSpec(2, 8), VkSpec(3, MaxPrimitives), VkSpec(4, (uint32)(MaxWidth * mScale)),
				VkSpec(5, (uint32)(0x8000 * (uint32)(mScale * mScale))), VkSpec(6, (uint32)mScale));
			mPipeBinUp = c.CreateComputePipeline(mModBin, &binSets[0], 1, 12, &binSpecUp[0], 7, "tile_binning_combined (upscaled)");
			if (mPipeBinUp == null) return Fail("pipeline tile_binning_combined (upscaled)");
		}
		CreateViGpu(); // also at 1x: the VI then reads the real RDRAM
		return true;
	}

	// update_upscaled_domain_pre (post = false) / _post: the pixel size and whether colour and depth share an address are specialization constants
	VkPipe DomainPipeline(bool post, int32 pixelLog2, bool alias)
	{
		int idx = pixelLog2 * 2 + (alias ? 1 : 0);
		if (post && mPipePost[idx] != null) return mPipePost[idx];
		if (!post && mPipePre[idx] != null) return mPipePre[idx];
		VkHandle[1] sets = .(mLDom);
		VkSpec[5] spec = .(VkSpec(0, mRamSize), VkSpec(1, (uint32)pixelLog2), VkSpec(2, alias ? 1 : 0), VkSpec(3, Workgroup), VkSpec(4, (uint32)(mScale * mScale)));
		let pipe = mCtx.CreateComputePipeline(post ? mModPost : mModPre, &sets[0], 1, 12, &spec[0], 5, post ? "update_upscaled_domain_post" : "update_upscaled_domain_pre");
		if (post) mPipePost[idx] = pipe; else mPipePre[idx] = pipe;
		return pipe;
	}

	VkPipe UberPipelineUp(int32 fmt, bool alias)
	{
		int idx = fmt * 2 + (alias ? 1 : 0);
		if (mPipeUberUp[idx] != null) return mPipeUberUp[idx];
		VkHandle[3] sets = .(mLUber0, mLUber1, mLUber2);
		VkSpec[8] spec = .(VkSpec(0, mRamSize), VkSpec(1, (uint32)fmt), VkSpec(2, alias ? 1 : 0), VkSpec(3, 8), VkSpec(4, 8),
			VkSpec(5, MaxPrimitives), VkSpec(6, (uint32)(MaxWidth * mScale)), VkSpec(7, (uint32)(mScaleLog2 << 1)));
		mPipeUberUp[idx] = mCtx.CreateComputePipeline(mModUber, &sets[0], 3, 20, &spec[0], 8, "ubershader (upscaled)");
		return mPipeUberUp[idx];
	}

	VkPipe UberPipeline(int32 fmt, bool alias)
	{
		int idx = fmt * 2 + (alias ? 1 : 0);
		if (mPipeUber[idx] != null) return mPipeUber[idx];
		VkHandle[3] sets = .(mLUber0, mLUber1, mLUber2);
		VkSpec[8] spec = .(VkSpec(0, mRamSize), VkSpec(1, (uint32)fmt), VkSpec(2, alias ? 1 : 0), VkSpec(3, 8), VkSpec(4, 8),
			VkSpec(5, MaxPrimitives), VkSpec(6, MaxWidth), VkSpec(7, 0));
		mPipeUber[idx] = mCtx.CreateComputePipeline(mModUber, &sets[0], 3, 20, &spec[0], 8, "ubershader");
		return mPipeUber[idx];
	}

	bool InitialClear()
	{
		let c = mCtx;
		if (!mZeroCopy) // (zero copy: the GPU buffers are the host arrays)
		{
			c.Write(mRdram, mHostRam, mRamSize, 0);
			c.Write(mHidden, mHostHidden, mRamSize / 2, 0);
		}
		c.Slot = 0;
		if (!c.BeginCommands()) return Fail("begin commands");
		c.CmdFill(mSpanSetups, 0);
		c.CmdFill(mBinning, 0);
		c.CmdFill(mBinningCoarse, 0);
		if (mScale > 1)
		{
			c.CmdFill(mUpRdram, 0);
			c.CmdFill(mRef, 0);
			c.CmdFill(mUpHidden, 0x03030303); // full coverage in every sample (rdp_renderer.cpp init_internal_upscaling_factor)
		}
		if (HasVi) c.CmdFill(mViOut, 0xff000000);
		c.CmdBarrier(VkConst.PIPE_TRANSFER, VkConst.ACCESS_TRANSFER_WRITE, VkConst.PIPE_COMPUTE_SHADER, VkConst.ACCESS_SHADER_READ | VkConst.ACCESS_SHADER_WRITE);
		if (!c.SubmitAndWait()) return Fail("initial clear");
		return true;
	}

	public static bool CheckLayouts(String error)
	{
		bool ok = true;
		if (sizeof(GpuTri) != 32) { error.Append("GpuTri "); ok = false; }
		if (sizeof(GpuAttr) != 128) { error.Append("GpuAttr "); ok = false; }
		if (sizeof(GpuDerived) != 56) { error.Append("GpuDerived "); ok = false; }
		if (sizeof(GpuScissor) != 16) { error.Append("GpuScissor "); ok = false; }
		if (sizeof(GpuStatic) != 32) { error.Append("GpuStatic "); ok = false; }
		if (sizeof(GpuDepthBlend) != 16) { error.Append("GpuDepthBlend "); ok = false; }
		if (sizeof(GpuIndices) != 16) { error.Append("GpuIndices "); ok = false; }
		if (sizeof(GpuTile) != 32) { error.Append("GpuTile "); ok = false; }
		if (sizeof(GpuSpanOffsets) != 16) { error.Append("GpuSpanOffsets "); ok = false; }
		if (sizeof(GpuJob) != 8) { error.Append("GpuJob "); ok = false; }
		if (sizeof(GpuUpload) != 64) { error.Append("GpuUpload "); ok = false; }
		if (sizeof(GpuFbInfo) != 16) { error.Append("GpuFbInfo "); ok = false; }
		return ok;
	}

	// ------------------------------------------------------------------------------------------------------------
	// stream building (Renderer::draw_shaded_primitive & friends)
	// ------------------------------------------------------------------------------------------------------------

	// Compare mode: the CPU renderer is about to modify RDRAM for the first item of a batch, remember the state before.
	public void BeforeCpuItem()
	{
		if (!mCompare || !mReady || mSnapValid) return;
		if (mSnapRam == null)
		{
			mSnapRam = (uint8*)Internal.StdMalloc(mRamSize);
			mSnapHidden = (uint8*)Internal.StdMalloc(mRamSize / 2);
		}
		Internal.MemCpy(mSnapRam, mHostRam, mRamSize);
		Internal.MemCpy(mSnapHidden, mHostHidden, mRamSize / 2);
		mSnapValid = true;
	}

	public void ColorFramebuffer(uint32 addr, uint32 width, int32 fmt)
	{
		if (mFbAddr != addr || mFbWidth != width || mFbFmt != fmt) FlushQueues();
		mFbAddr = addr;
		mFbWidth = width;
		mFbFmt = fmt;
	}

	public void DepthFramebuffer(uint32 addr)
	{
		if (mFbDepthAddr != addr) FlushQueues();
		mFbDepthAddr = addr;
	}

	// Renderer::tmem_upload_needs_flush
	public bool TmemUploadNeedsFlush(uint32 addr)
	{
		if (mColorWritePending)
		{
			uint32 offset = (addr - mFbAddr) & (mRamSize - 1);
			uint32 pending = mFbDeducedHeight * mFbWidth;
			switch (mFbFmt)
			{
			case RdpC.Fb5551, RdpC.FbI8: offset >>= 1;
			case RdpC.Fb8888: offset >>= 2;
			default:
			}
			if (offset < pending) return true;
		}
		if (mDepthWritePending)
		{
			uint32 offset = (addr - mFbDepthAddr) & (mRamSize - 1);
			uint32 pending = mFbDeducedHeight * mFbWidth;
			offset >>= 1;
			if (offset < pending) return true;
		}
		return false;
	}

	// The CPU renderer owns TMEM: snapshots of it are the "tile instances" the ubershader samples from
	// (instance 0 = before the first upload of the batch, instance i + 1 = after upload i).
	uint32* mCpuTmem;
	public void SetCpuTmem(uint32* tmem) { mCpuTmem = tmem; }

	// The build slot's snapshot buffer must not be read by a batch still in flight: wait for that slot's previous batch (rare, the
	// ring is deep enough that it has normally finished long ago).
	void EnsureBuildSlot()
	{
		if (mSlotHeld) return;
		mSlotHeld = true;
		if (!mSlots[mCur].busy) return;
		int64 t0 = Internal.GetTickCountMicro();
		if (!RunJob(2)) { Log(scope $"GPU RDP failed, falling back to the CPU renderer: {mError}"); mReady = false; }
		mTFiber += Internal.GetTickCountMicro() - t0;
	}

	void SnapshotTmem(int index)
	{
		if (mCpuTmem == null || !mReady) return;
		EnsureBuildSlot();
		mCtx.Write(mSlots[mCur].inst, mCpuTmem, 0x1000, (uint64)index * 0x1000);
	}

	// before the CPU applies an upload
	public void PrepareUpload()
	{
		if (mUploadCount == 0) SnapshotTmem(0);
	}

	// after the CPU applied the upload to its TMEM
	public void AddUpload(ref RdpUpload u)
	{
		GpuUpload g = default;
		g.width = u.width; g.height = u.height;
		g.minTMod = u.minTMod; g.maxTMod = u.maxTMod;
		g.vramAddr = u.vramAddr; g.vramWidth = u.vramWidth; g.vramSize = u.vramSize; g.vramEffectiveWidth = u.vramEffectiveWidth;
		g.tmemOffset = u.tmemOffset; g.tmemStrideWords = u.tmemStrideWords; g.tmemSize = u.tmemSize; g.tmemFmt = u.tmemFmt;
		g.mode = u.mode; g.invTmemStrideWords = u.invTmemStrideWords; g.dxt = u.dxt;
		mUploads[mUploadCount++] = g;
		SnapshotTmem(mUploadCount);
		mUploadsTotal++;
		if (mUploadCount + 1 >= MaxTmemInstances) FlushQueues();
	}

	// ---- combiner normalisation (normalize_static_state) ----
	static uint8 NormRgbMulAdd(int32 v)
	{
		switch (v) { case 7, 1, 2, 0, 6, 4: return (uint8)v; default: return 8; }
	}
	static uint8 NormRgbMulSub(int32 v)
	{
		switch (v) { case 0, 1, 2, 4, 7: return (uint8)v; default: return 8; }
	}
	static uint8 NormRgbMul(int32 v)
	{
		switch (v) { case 0, 7, 1, 2, 8, 9, 4, 11, 13, 15: return (uint8)v; default: return 16; }
	}
	static uint8 NormRgbAdd(int32 v)
	{
		switch (v) { case 1, 2, 0, 6, 4: return (uint8)v; default: return 7; }
	}
	static uint8 NormAlphaAddSub(int32 v)
	{
		switch (v) { case 0, 1, 2, 4, 6: return (uint8)v; default: return 7; }
	}
	static uint8 NormAlphaMul(int32 v)
	{
		switch (v) { case 0, 1, 2, 4: return (uint8)v; default: return 7; }
	}

	static void PackComb(uint8* o, int32* rgb, int32* alpha)
	{
		o[0] = NormRgbMulAdd(rgb[0]);
		o[1] = NormRgbMulSub(rgb[1]);
		o[2] = NormRgbMul(rgb[2]);
		o[3] = NormRgbAdd(rgb[3]);
		o[4] = NormAlphaAddSub(alpha[0]);
		o[5] = NormAlphaAddSub(alpha[1]);
		o[6] = NormAlphaMul(alpha[2]);
		o[7] = NormAlphaAddSub(alpha[3]);
	}

	static void PackConst(uint8* o, ref RdpCombConst c)
	{
		for (int i < 4)
		{
			o[i] = (uint8)c.muladd[i];
			o[4 + i] = (uint8)c.mulsub[i];
			o[8 + i] = (uint8)c.mul[i];
			o[12 + i] = (uint8)c.add[i];
		}
	}

	// Called after the CPU renderer's DrawPrimitive has prepared `p` (fixups, derived setup, static state deduction).
	public void AddPrimitive(RdpPrim* p, uint32 fbWidth)
	{
		if (!mReady) return;
		mPrims++;

		// span jobs (allocate_span_jobs)
		GpuSpanOffsets so = default;
		int32 minSub = RdpC.Max(p.setup.yh, p.scissor.ylo);
		int32 minLine = minSub >> 2;
		int32 maxSub = RdpC.Min(p.setup.yl - 1, p.scissor.yhi - 1);
		int32 maxLine = maxSub >> 2;
		if (maxLine < minLine)
		{
			so.offset = 0; so.ylo = 0; so.yhi = -1;
		}
		else
		{
			int32 height = RdpC.Min(RdpC.Max(maxLine - minLine + 2, 0), 1024);
			int32 numJobs = (height + Workgroup - 1) / Workgroup;
			so.offset = (int32)(mJobs.mCount * Workgroup);
			so.ylo = minLine;
			so.yhi = maxLine;
			for (int32 i < numJobs)
			{
				GpuJob job = default;
				job.primitiveIndex = (uint16)mTri.mCount;
				job.baseY = (uint16)(minLine + Workgroup * i);
				job.maxY = (uint16)(maxLine + 1);
				mJobs.Add(job);
			}
		}
		mSpanOff.Add(so);

		// update_deduced_height
		{
			int32 maxSub2 = RdpC.Min(p.setup.yl - 1, p.scissor.yhi - 1);
			int32 h = RdpC.Max((maxSub2 >> 2) + 1, 0);
			if ((uint32)h > mFbDeducedHeight) mFbDeducedHeight = (uint32)h;
		}

		GpuTri t = default;
		t.xh = p.setup.xh; t.xm = p.setup.xm; t.xl = p.setup.xl;
		t.yh = (int16)p.setup.yh; t.ym = (int16)p.setup.ym; t.yl = (int16)p.setup.yl;
		t.dxhdy = p.setup.dxhdy; t.dxmdy = p.setup.dxmdy; t.dxldy = p.setup.dxldy;
		t.flags = (uint8)p.setup.flags;
		t.tile = (uint8)p.setup.tile;
		mTri.Add(t);

		GpuAttr a = default;
		for (int i < 4)
		{
			a.v[i] = p.attr.rgba[i];
			a.v[4 + i] = p.attr.drgbaDx[i];
			a.v[8 + i] = p.attr.drgbaDe[i];
			a.v[12 + i] = p.attr.drgbaDy[i];
			a.v[16 + i] = p.attr.stzw[i];
			a.v[20 + i] = p.attr.dstzwDx[i];
			a.v[24 + i] = p.attr.dstzwDe[i];
			a.v[28 + i] = p.attr.dstzwDy[i];
		}
		mAttr.Add(a);

		GpuDerived d = default;
		PackConst(&d.c0[0], ref p.derived.c[0]);
		PackConst(&d.c1[0], ref p.derived.c[1]);
		for (int i < 4)
		{
			d.fog[i] = (uint8)p.derived.fog[i];
			d.blend[i] = (uint8)p.derived.blend[i];
			d.convert[i] = (int16)p.derived.factors[i];
		}
		d.fillColor = p.derived.fillColor;
		d.dz = (uint16)p.derived.dz;
		d.dzCompressed = (uint8)p.derived.dzCompressed;
		d.minLod = (uint8)p.derived.minLod;
		mDerived.Add(d);

		GpuScissor sc = default;
		sc.xlo = (uint32)p.scissor.xlo; sc.ylo = (uint32)p.scissor.ylo; sc.xhi = (uint32)p.scissor.xhi; sc.yhi = (uint32)p.scissor.yhi;
		mScissor.Add(sc);

		// static rasterization state (normalize_static_state)
		GpuStatic ss = default;
		ss.flags = (uint32)p.staticFlags;
		ss.dither = (uint32)p.dither;
		if ((p.staticFlags & RdpC.RFill) == 0)
		{
			PackComb(&ss.comb0[0], &p.combRgb0[0], &p.combAlpha0[0]);
			PackComb(&ss.comb1[0], &p.combRgb1[0], &p.combAlpha1[0]);
			if ((p.staticFlags & RdpC.RCopy) != 0)
			{
				// copy mode keeps no combiner
				for (int i < 8) { ss.comb0[i] = 0; ss.comb1[i] = 0; }
			}
		}
		GpuDepthBlend db = default;
		for (int i < 4) { db.blend0[i] = (uint8)p.blend0[i]; db.blend1[i] = (uint8)p.blend1[i]; }
		db.flags = (uint32)p.dbFlags;
		db.coverageMode = (uint8)p.coverageMode;
		db.zMode = (uint8)p.zMode;

		GpuIndices ix = default;
		ix.staticIndex = (uint8)mStaticCache.Add(ss);
		ix.depthBlendIndex = (uint8)mDepthBlendCache.Add(db);
		ix.tileInstanceIndex = (uint8)mUploadCount;
		for (int i < 8)
		{
			GpuTile gt = default;
			let rt = ref p.tiles[i];
			gt.slo = rt.slo; gt.shi = rt.shi; gt.tlo = rt.tlo; gt.thi = rt.thi;
			gt.offset = rt.offset; gt.stride = rt.stride;
			gt.fmt = (uint8)rt.fmt; gt.size = (uint8)rt.size; gt.palette = (uint8)rt.palette;
			gt.maskS = (uint8)rt.maskS; gt.shiftS = (uint8)rt.shiftS; gt.maskT = (uint8)rt.maskT; gt.shiftT = (uint8)rt.shiftT;
			gt.flags = (uint8)rt.flags;
			ix.tileIndices[i] = (uint8)mTileCache.Add(gt);
		}
		mIndices.Add(ix);

		mColorWritePending = true;
		if ((p.dbFlags & RdpC.DbDepthUpdate) != 0) mDepthWritePending = true;

		if (NeedFlush()) FlushQueues();
	}

	bool NeedFlush()
	{
		bool cacheFull = mStaticCache.Full || mDepthBlendCache.Full || (mTileCache.mCount + 8 > MaxTileInfoStates);
		bool triFull = mTri.Full;
		bool spanFull = (mJobs.mCount * Workgroup + MaxHeight > MaxSpanSetups);
		return cacheFull || triFull || spanFull;
	}

	void ResetContext()
	{
		mStaticCache.Reset();
		mDepthBlendCache.Reset();
		mTileCache.Reset();
		mTri.Reset();
		mAttr.Reset();
		mDerived.Reset();
		mScissor.Reset();
		mIndices.Reset();
		mSpanOff.Reset();
		mJobs.Reset();
		mFbDeducedHeight = 0;
		mColorWritePending = false;
		mDepthWritePending = false;
		mUploadCount = 0;
		mSnapValid = false;
		mSlotHeld = false; // the next batch picks (and if needed waits for) its slot when it first snapshots TMEM
	}

	// ------------------------------------------------------------------------------------------------------------
	// execution
	// ------------------------------------------------------------------------------------------------------------
	public void FlushQueues()
	{
		if (mUploadCount == 0 && mJobs.mCount == 0)
		{
			mBasePrimitiveIndex += (uint32)mTri.mCount;
			ResetContext();
			return;
		}
		if (mReady)
		{
			if (mUploadCount == 0) SnapshotTmem(0); // no upload in this batch: TMEM is unchanged since the batch began
			int64 tFiber0 = Internal.GetTickCountMicro();
			bool executed = Execute();
			mTFiber += Internal.GetTickCountMicro() - tFiber0;
			if (!executed)
			{
				String d = scope .();
				DescribeBatch(d);
				Log(scope $"GPU RDP failed, falling back to the CPU renderer: {mError}");
				Log(scope $"  failing batch: {d}");
				mReady = false;
			}
			else if (mFlushes <= 30)
			{
				String d = scope .();
				DescribeBatch(d);
				Log(scope $"GPU RDP ok, {d}");
			}
		}
		mBasePrimitiveIndex += (uint32)mTri.mCount;
		ResetContext();
	}

	static void FbInfo(int32 fmt, out uint32 size, out uint32 mask, out uint32 shift)
	{
		switch (fmt)
		{
		case RdpC.FbI4: size = 0; mask = 0; shift = 0;
		case RdpC.FbI8: size = 1; mask = ~7U; shift = 3;
		case RdpC.Fb5551, RdpC.FbIa88: size = 2; mask = ~3U; shift = 2;
		default: size = 4; mask = ~1U; shift = 1;
		}
	}

	uint32 ColorBytes()
	{
		uint32 pixels = mFbWidth * mFbDeducedHeight;
		switch (mFbFmt)
		{
		case RdpC.Fb8888: return pixels * 4;
		case RdpC.Fb5551, RdpC.FbIa88: return pixels * 2;
		default: return pixels;
		}
	}

	bool ExecuteImpl()
	{
		let c = mCtx;
		mFlushes++;
		int64 tStart = Internal.GetTickCountMicro();
		bool needPass = mFbWidth != 0 && mFbDeducedHeight != 0 && mJobs.mCount != 0;
		// TMEM uploads are executed by the CPU renderer (its TMEM snapshots are the "tile instances"), the GPU only draws.
		if (!needPass) return true;

		// the build slot must be free (EnsureBuildSlot normally did this when the batch started)
		let slot = mSlots[mCur];
		if (slot.busy && !RetireUntilFree()) return false;

		uint32 colorBytes0 = Min32(ColorBytes(), (uint32)(mRamSize - Min32(mFbAddr, mRamSize)));
		uint32 depthBytes0 = Min32(mFbWidth * mFbDeducedHeight * 2, (uint32)(mRamSize - Min32(mFbDepthAddr, mRamSize)));
		if (!mZeroCopy)
		{
			// Copy path: the GPU works on its own copy of RDRAM. The previous batch's results must be in host RDRAM before the
			// new batch's framebuffer ranges are copied over (compare mode: the state before the batch).
			if (mBusy > 0 && !ResolveImpl()) return false;
			uint8* srcRam = mCompare && mSnapValid ? mSnapRam : mHostRam;
			uint8* srcHidden = mCompare && mSnapValid ? mSnapHidden : mHostHidden;
			// Only the framebuffers matter to the shader (textures come from the CPU-side TMEM snapshots): copy just those ranges.
			UploadRange(srcRam, srcHidden, mFbAddr, colorBytes0);
			UploadRange(srcRam, srcHidden, mFbDepthAddr, depthBytes0);
		}

		// stream buffers
		if (mTri.mCount > 0)
		{
			c.Write(slot.tri, mTri.mElems, (uint64)mTri.mCount * 32);
			c.Write(slot.attr, mAttr.mElems, (uint64)mAttr.mCount * 128);
			c.Write(slot.derived, mDerived.mElems, (uint64)mDerived.mCount * 56);
			c.Write(slot.scissor, mScissor.mElems, (uint64)mScissor.mCount * 16);
			c.Write(slot.indices, mIndices.mElems, (uint64)mIndices.mCount * 16);
			c.Write(slot.spanOff, mSpanOff.mElems, (uint64)mSpanOff.mCount * 16);
		}
		if (mStaticCache.mCount > 0) c.Write(slot.stat, mStaticCache.mElems, (uint64)mStaticCache.mCount * 32);
		if (mDepthBlendCache.mCount > 0) c.Write(slot.depthBlend, mDepthBlendCache.mElems, (uint64)mDepthBlendCache.mCount * 16);
		if (mTileCache.mCount > 0) c.Write(slot.tile, mTileCache.mElems, (uint64)mTileCache.mCount * 32);
		if (mJobs.mCount > 0) c.Write(slot.jobs, mJobs.mElems, (uint64)mJobs.mCount * 8);
		if (mUploadCount > 0) c.Write(mBUploads, mUploads, (uint64)mUploadCount * 64);

		GpuFbInfo fbi = default;
		uint32 fbSize, dxMask, dxShift;
		FbInfo(mFbFmt, out fbSize, out dxMask, out dxShift);
		fbi.fbSize = fbSize; fbi.dxMask = dxMask; fbi.dxShift = dxShift;
		fbi.basePrimitiveIndex = mBasePrimitiveIndex;
		c.Write(slot.fbInfo, &fbi, 16);

		int64 tPrepared = Internal.GetTickCountMicro();
		c.Slot = mCur;
		if (!c.BeginCommands()) return Fail("begin commands");
		const uint32 CS = VkConst.PIPE_COMPUTE_SHADER;
		const uint32 RW = VkConst.ACCESS_SHADER_READ | VkConst.ACCESS_SHADER_WRITE;
		// earlier batches may still be running: their writes (framebuffer, depth, span setups, binning) come first
		c.CmdBarrier(CS, RW, CS, RW);

		{
			// phase 1: span setup + tile binning (own submit, so a failure names the phase)
			// span setup
			VkHandle[2] spanSets = .(slot.sSpan0, slot.sSpan1);
			c.CmdBind(mPipeSpan, &spanSets[0], 2);
			c.CmdDispatch((uint32)mJobs.mCount);

			// tile binning
			uint32[3] push = .(mFbWidth, mFbDeducedHeight, (uint32)mTri.mCount);
			VkHandle[1] binSets = .(slot.sBin0);
			c.CmdBind(mPipeBin, &binSets[0], 1);
			c.CmdPush(mPipeBin, &push[0], 12);
			uint32 prims32 = ((uint32)mTri.mCount + 31) / 32;
			uint32 ntx = (mFbWidth + 7) / 8;
			uint32 nty = (mFbDeducedHeight + 7) / 8;
			c.CmdDispatch(prims32, (ntx + 7) / 8, (nty + 3) / 4);
		}
		bool up = mScale > 1 && (mFbFmt == RdpC.Fb5551 || mFbFmt == RdpC.Fb8888) && mFbWidth >= 256; // should_render_upscaled()
		if (up)
		{
			// "pre": words the CPU changed since the last batch are copied into every sample of the upscaled framebuffer
			if (!RecordDomainPass(false, mFbAddr, mFbDepthAddr, mFbWidth * mFbDeducedHeight, mFbFmt == RdpC.Fb8888 ? 2 : 1)) return Fail("update_upscaled_domain_pre pipeline");
		}
		c.CmdBarrier(CS, VkConst.ACCESS_SHADER_WRITE, CS, RW);
		if (mSplit)
		{
			if (!c.SubmitAndWait()) return Fail("submit (span setup + tile binning)");
			if (!c.BeginCommands()) return Fail("begin commands (phase 2)");
		}

		{
			// phase 2: the ubershader
			let pipe = UberPipeline(mFbFmt, mFbAddr == mFbDepthAddr);
			if (pipe == null) return Fail("ubershader pipeline");
			VkHandle[3] sets = .(slot.sUber0, slot.sUber1, slot.sUber2);
			c.CmdBind(pipe, &sets[0], 3);
			uint32 addrIndex;
			switch (mFbFmt)
			{
			case RdpC.FbI4, RdpC.FbI8: addrIndex = mFbAddr;
			case RdpC.Fb5551, RdpC.FbIa88: addrIndex = mFbAddr >> 1;
			default: addrIndex = mFbAddr >> 2;
			}
			uint32 prims32 = ((uint32)mTri.mCount + 31) / 32;
			uint32[5] push = .(addrIndex, mFbDepthAddr >> 1, mFbWidth, mFbDeducedHeight, (1U << prims32) - 1);
			c.CmdPush(pipe, &push[0], 20);
			c.CmdTimestamp(0, CS);
			c.CmdDispatch((mFbWidth + 7) / 8, (mFbDeducedHeight + 7) / 8);
			c.CmdTimestamp(1, CS);
		}
		if (up && !RecordUpscaledPass(slot)) return Fail("upscaled pass");
		c.CmdBarrier(CS, VkConst.ACCESS_SHADER_WRITE, VkConst.PIPE_HOST, VkConst.ACCESS_HOST_READ);
		int64 tBeforeSubmit = Internal.GetTickCountMicro();
		// split mode waits inside the phases; otherwise the batch runs while the emulated CPU goes on (resolved lazily)
		if (!c.Submit()) return Fail("submit (ubershader)");
		int64 tAfterSubmit = Internal.GetTickCountMicro();
		mTPrepare += tPrepared - tStart;
		mTSubmit += tAfterSubmit - tBeforeSubmit;
		mTRecord += tBeforeSubmit - tPrepared;

		slot.colorAddr = mFbAddr; slot.colorBytes = colorBytes0;
		slot.depthAddr = mFbDepthAddr; slot.depthBytes = depthBytes0;
		slot.depthWrite = mDepthWritePending;
		slot.busy = true;
		mBusy++;
		mCur = (mCur + 1) % Slots;
		if (mCompare || mSplit) return ResolveImpl(); // compare mode and diagnostics stay synchronous
		return true;
	}

	// update_upscaled_domain_pre / _post over `pixels` pixels of colour (pixelLog2: 1 = 16 bit, 2 = 32 bit) at addr and 16 bit depth at depthAddr
	// (Renderer::submit_update_upscaled_domain): whole words only, so the range is widened to a multiple of 4 bytes.
	bool RecordDomainPass(bool post, uint32 addrIn, uint32 depthIn, uint32 pixels, int32 pixelLog2)
	{
		let c = mCtx;
		uint32 addr = addrIn & ~3U;
		uint32 depthAddr = depthIn & ~3U;
		uint32 alignPixels = 4U >> (uint32)pixelLog2;
		uint32 num = (pixels + alignPixels - 1) & ~(alignPixels - 1);
		let pipe = DomainPipeline(post, pixelLog2, addr == depthAddr);
		if (pipe == null) return false;
		VkHandle[1] sets = .(mSDom);
		c.CmdBind(pipe, &sets[0], 1);
		uint32[3] push = .(num, addr >> (uint32)pixelLog2, depthAddr >> 1);
		c.CmdPush(pipe, &push[0], 12);
		c.CmdDispatch((num + (uint32)Workgroup - 1) / (uint32)Workgroup);
		return true;
	}

	// The second half of Renderer::submit_render_pass + submit_render_pass_upscaled: after the 1x ubershader has written the real RDRAM, "post" copies the
	// result into the reference (so the next "pre" does not mistake the RDP's own writes for CPU writes), then the same primitives are rendered again at
	// F times the resolution into the multisampled RDRAM.
	bool RecordUpscaledPass(GpuSlot slot)
	{
		let c = mCtx;
		const uint32 CS = VkConst.PIPE_COMPUTE_SHADER;
		const uint32 RW = VkConst.ACCESS_SHADER_READ | VkConst.ACCESS_SHADER_WRITE;
		uint32 f = (uint32)mScale;
		c.CmdBarrier(CS, VkConst.ACCESS_SHADER_WRITE, CS, RW);
		if (!RecordDomainPass(true, mFbAddr, mFbDepthAddr, mFbWidth * mFbDeducedHeight, mFbFmt == RdpC.Fb8888 ? 2 : 1)) return false;
		c.CmdBarrier(CS, VkConst.ACCESS_SHADER_WRITE, CS, RW);

		uint32 w = mFbWidth * f, h = mFbDeducedHeight * f;
		uint32 prims32 = ((uint32)mTri.mCount + 31) / 32;
		{
			VkHandle[2] spanSets = .(slot.sSpan0, slot.sSpan1);
			c.CmdBind(mPipeSpanUp, &spanSets[0], 2);
			c.CmdDispatch((uint32)mJobs.mCount);

			uint32[3] push = .(w, h, (uint32)mTri.mCount);
			VkHandle[1] binSets = .(slot.sBin0);
			c.CmdBind(mPipeBinUp, &binSets[0], 1);
			c.CmdPush(mPipeBinUp, &push[0], 12);
			uint32 ntx = (w + 7) / 8;
			uint32 nty = (h + 7) / 8;
			c.CmdDispatch(prims32, (ntx + 7) / 8, (nty + 3) / 4);
		}
		c.CmdBarrier(CS, VkConst.ACCESS_SHADER_WRITE, CS, RW);
		{
			let pipe = UberPipelineUp(mFbFmt, mFbAddr == mFbDepthAddr);
			if (pipe == null) return false;
			VkHandle[3] sets = .(slot.sUberUp0, slot.sUber1, slot.sUber2);
			c.CmdBind(pipe, &sets[0], 3);
			uint32 addrIndex = mFbFmt == RdpC.Fb8888 ? mFbAddr >> 2 : mFbAddr >> 1;
			uint32[5] push = .(addrIndex, mFbDepthAddr >> 1, w, h, (1U << prims32) - 1);
			c.CmdPush(pipe, &push[0], 20);
			c.CmdDispatch((w + 7) / 8, (h + 7) / 8);
		}
		return true;
	}

	// ---- VI scan-out from the upscaled domain ----
	// The CPU's video interface (Vi.bf) samples the picture itself, so it needs the F*F planes of the range it scans out. The range is first brought up to
	// date with "pre" (frames the CPU or RSP wrote, or frames rendered without upscaling, show up in every sample) and then copied plane by plane into a
	// host readable buffer: plane p is at ScanPtr + p * mScanStride, sample (sx, sy) of a pixel is plane sy * F + sx.
	public uint8* ScanPtr => (uint8*)mCtx.MappedPtr(mScanout);
	public uint8* ScanHiddenPtr => (uint8*)mCtx.MappedPtr(mScanoutH); // planes of the hidden RDRAM (16 bit pixels only): plane p at p * mScanHiddenStride, one byte per pixel

	// fiber side. addr / bytes: the scan-out range in RDRAM, pixelLog2: 1 = 16 bit, 2 = 32 bit. False when it cannot be provided (the VI then repeats pixels).
	public bool ReadScanout(uint32 addr, uint32 bytes, int32 pixelLog2, bool withHidden)
	{
		if (!mReady || mScale <= 1 || mScanout == null || mScanoutH == null) return false;
		uint32 a = addr & ~3U;
		if (a >= mRamSize) return false;
		uint32 n = (bytes + (addr - a) + 3) & ~3U;
		if (n > (uint32)ScanMax || a + n > mRamSize) return false;
		FlushQueues();
		ResolvePending();
		if (!mReady) return false;
		mScanAddr = a;
		mScanBytes = n;
		mScanLog2 = pixelLog2;
		mScanBase = a;
		mScanStride = n;
		mScanHidden = withHidden && pixelLog2 == 1;
		mScanHiddenStride = n >> 1;
		if (!RunJob(3))
		{
			Log(scope $"GPU RDP failed, falling back to the CPU renderer: {mError}");
			mReady = false;
			return false;
		}
		return true;
	}

	// worker side (all batches are retired, so the build slot's command buffer is free)
	bool ScanoutImpl()
	{
		let c = mCtx;
		if (!mZeroCopy) UploadRange(mHostRam, mHostHidden, mScanAddr, mScanBytes); // the GPU copy of RDRAM must hold what the CPU wrote
		c.Slot = mCur;
		if (!c.BeginCommands()) return Fail("begin commands (scan-out)");
		const uint32 CS = VkConst.PIPE_COMPUTE_SHADER;
		const uint32 RW = VkConst.ACCESS_SHADER_READ | VkConst.ACCESS_SHADER_WRITE;
		c.CmdBarrier(CS, RW, CS, RW);
		// colour only (alias = true skips the depth part of the shader): pixels = bytes >> pixel size
		if (!RecordDomainPass(false, mScanAddr, mScanAddr, mScanBytes >> (uint32)mScanLog2, mScanLog2)) return Fail("update_upscaled_domain_pre pipeline (scan-out)");
		c.CmdBarrier(CS, VkConst.ACCESS_SHADER_WRITE, VkConst.PIPE_TRANSFER, VkConst.ACCESS_TRANSFER_READ);
		uint32 planes = (uint32)(mScale * mScale);
		for (uint32 p = 0; p < planes; p++)
			c.CmdCopy(mUpRdram, mScanout, mScanBytes, (uint64)p * mRamSize + mScanAddr, (uint64)p * mScanStride);
		if (mScanHidden)
			for (uint32 p = 0; p < planes; p++)
				c.CmdCopy(mUpHidden, mScanoutH, mScanBytes >> 1, (uint64)p * (mRamSize / 2) + (mScanAddr >> 1), (uint64)p * mScanHiddenStride);
		c.CmdBarrier(VkConst.PIPE_TRANSFER, VkConst.ACCESS_TRANSFER_WRITE, VkConst.PIPE_HOST, VkConst.ACCESS_HOST_READ);
		if (!c.SubmitAndWait()) return Fail("submit (scan-out)");
		return true;
	}

	// ---- GPU video interface ----
	// tools/vi.comp: extract -> anti-aliasing fetch filter -> divot filter -> bilinear scale + gamma, entirely on the GPU. The result is read back as the
	// finished (640 F) x (height F) picture. Not fatal when it cannot be set up: the CPU filters (ViFilter.bf) do the same work.
	void CreateViGpu()
	{
		let c = mCtx;
		String path = scope .();
		Path.InternalCombine(path, mShaderDir, "shaders/vi.spv");
		var data = scope List<uint8>();
		bool readOk = !(File.ReadAll(path, data) case .Err);
		if (!readOk || data.Count < 100 || (data.Count & 3) != 0)
		{
			Log("GPU RDP: shaders/vi.spv not found, the video filters stay on the CPU");
			return;
		}
		uint64 f = (uint64)mScale;
		uint64 texBytes = (704 * f + 16) * (584 * f + 8) * 4;
		uint64 outBytes = (640 * f) * (576 * f) * 4;
		uint32 st = VkConst.BUF_STORAGE;
		mViRaw = c.CreateBuffer(texBytes, st, .Device, "vi-raw");
		mViAa = c.CreateBuffer(texBytes, st, .Device, "vi-aa");
		mViDv = c.CreateBuffer(texBytes, st, .Device, "vi-divot");
		mViOut = c.CreateBuffer(outBytes, st | VkConst.BUF_TRANSFER_SRC | VkConst.BUF_TRANSFER_DST, .Device, "vi-output");
		mViRead = c.CreateBuffer(outBytes, VkConst.BUF_TRANSFER_DST, .Readback, "vi-readback");
		mViGamma = c.CreateBuffer(16640, st, .Upload, "vi-gamma");
		bool ok = mViRaw != null && mViAa != null && mViDv != null && mViOut != null && mViRead != null && mViGamma != null;
		if (ok)
		{
			uint8[16640] gamma = ViLutData.Gamma;
			c.Write(mViGamma, &gamma[0], 16640);
			const uint32 S = VkConst.DESC_STORAGE_BUFFER;
			uint32[7] types = .(S, S, S, S, S, S, S);
			ok = c.CreateSetLayout(&types[0], 7, out mLVi) && c.AllocateSet(mPool, mLVi, out mSVi) && c.CreateShaderModule((uint32*)data.Ptr, data.Count / 4, out mModVi);
		}
		if (ok)
		{
			const uint32 S = VkConst.DESC_STORAGE_BUFFER;
			let srcRam = mScale > 1 ? mUpRdram : mRdram; // 1x: plane 0 is the real RDRAM, the shader addressing is the same
			let srcHid = mScale > 1 ? mUpHidden : mHidden;
			c.WriteBinding(mSVi, 0, S, srcRam, 0, srcRam.size);
			c.WriteBinding(mSVi, 1, S, srcHid, 0, srcHid.size);
			c.WriteBinding(mSVi, 2, S, mViRaw, 0, mViRaw.size);
			c.WriteBinding(mSVi, 3, S, mViAa, 0, mViAa.size);
			c.WriteBinding(mSVi, 4, S, mViDv, 0, mViDv.size);
			c.WriteBinding(mSVi, 5, S, mViOut, 0, mViOut.size);
			c.WriteBinding(mSVi, 6, S, mViGamma, 0, mViGamma.size);
			VkHandle[1] sets = .(mLVi);
			for (int p < 4)
			{
				VkSpec[2] spec = .(VkSpec(0, (uint32)p), VkSpec(1, mRamSize));
				mPipeVi[p] = c.CreateComputePipeline(mModVi, &sets[0], 1, 112, &spec[0], 2, "vi");
				if (mPipeVi[p] == null) { ok = false; break; }
			}
		}
		if (!ok)
		{
			Log(scope $"GPU RDP: the GPU video interface could not be set up ({c.Error}), the video filters stay on the CPU");
			return;
		}
		HasVi = true;
	}

	// fiber side. p: the VI state (flags, geometry, see tools/vi.comp), [loBytes, loBytes + bytes) the part of RDRAM that the VI reads (with the filters'
	// borders), pixelLog2 1 = 16 bit / 2 = 32 bit. The finished picture (hiW x rows pixels) is written to dst.
	public bool RunVi(ref ViParams p, uint32 loBytes, uint32 bytes, int32 pixelLog2, bool clearOutput, uint32* dst, int32 rows)
	{
		if (!mReady || mCompare || !HasVi) return false;
		uint32 a = loBytes & ~3U;
		if (a >= mRamSize) return false;
		uint32 n = (bytes + (loBytes - a) + 3) & ~3U;
		if (a + n > mRamSize) return false;
		if (p.w > (int32)(704 * mScale + 8) || p.h > (int32)(584 * mScale) || (int64)p.hiW * rows * 4 > (int64)mViOut.size) return false;
		FlushQueues();
		ResolvePending();
		if (!mReady) return false;
		mScanAddr = a;
		mScanBytes = n;
		mScanLog2 = pixelLog2;
		mViP = p;
		mViClear = clearOutput;
		mViRows = rows;
		mViDst = dst;
		if (!RunJob(4))
		{
			Log(scope $"GPU RDP failed, falling back to the CPU renderer: {mError}");
			mReady = false;
			return false;
		}
		return true;
	}

	// worker side
	bool ViImpl()
	{
		let c = mCtx;
		if (!mZeroCopy) UploadRange(mHostRam, mHostHidden, mScanAddr, mScanBytes);
		c.Slot = mCur;
		if (!c.BeginCommands()) return Fail("begin commands (video interface)");
		const uint32 CS = VkConst.PIPE_COMPUTE_SHADER;
		const uint32 RW = VkConst.ACCESS_SHADER_READ | VkConst.ACCESS_SHADER_WRITE;
		c.CmdBarrier(CS, RW, CS, RW);
		// words written by the CPU / RSP (or by a frame that was not rendered upscaled) reach every sample
		if (mScale > 1 && !RecordDomainPass(false, mScanAddr, mScanAddr, mScanBytes >> (uint32)mScanLog2, mScanLog2)) return Fail("update_upscaled_domain_pre pipeline (video interface)");
		if (mViClear) c.CmdFill(mViOut, 0xff000000);
		c.CmdBarrier(CS | VkConst.PIPE_TRANSFER, VkConst.ACCESS_SHADER_WRITE | VkConst.ACCESS_TRANSFER_WRITE, CS, RW);

		ref ViParams vp = ref mViP;
		VkHandle[1] sets = .(mSVi);
		for (int pass < 4)
		{
			if (pass == 1 && (vp.flags & 256) == 0) continue; // anti-aliasing filter off
			if (pass == 2 && (vp.flags & 512) == 0) continue; // divot filter off
			let pipe = mPipeVi[pass];
			c.CmdBind(pipe, &sets[0], 1);
			c.CmdPush(pipe, &vp, 112);
			uint32 gx, gy;
			switch (pass)
			{
			case 0: gx = (uint32)vp.rw; gy = (uint32)vp.h + 2;
			case 1: gx = (uint32)vp.aw; gy = (uint32)vp.h;
			case 2: gx = (uint32)vp.w; gy = (uint32)vp.h;
			default: gx = (uint32)vp.outCols; gy = (uint32)(vp.rows << vp.l);
			}
			c.CmdDispatch((gx + 7) / 8, (gy + 7) / 8);
			c.CmdBarrier(CS, VkConst.ACCESS_SHADER_WRITE, CS, RW);
		}
		uint64 bytes = (uint64)vp.hiW * (uint64)mViRows * 4;
		c.CmdBarrier(CS, VkConst.ACCESS_SHADER_WRITE, VkConst.PIPE_TRANSFER, VkConst.ACCESS_TRANSFER_READ);
		c.CmdCopy(mViOut, mViRead, bytes);
		c.CmdBarrier(VkConst.PIPE_TRANSFER, VkConst.ACCESS_TRANSFER_WRITE, VkConst.PIPE_HOST, VkConst.ACCESS_HOST_READ);
		if (!c.SubmitAndWait()) return Fail("submit (video interface)");
		Internal.MemCpy(mViDst, c.MappedPtr(mViRead), (int)bytes);
		return true;
	}

	// ---- asynchronous completion ----
	// Submitted batches keep running while the emulated CPU goes on. Their results are in host RDRAM (zero copy) or in the GPU's
	// copy of it (copy path, brought back when the batch retires) only once the batch has finished, so every reader waits first:
	// the VI before it scans the picture out, a TMEM load or RSP DMA that reads a framebuffer range of a batch in flight, and
	// (copy path only) Sync_Full and the next batch.
	GpuSlot OldestBusy => mSlots[(mCur - mBusy + Slots * 2) % Slots];

	// worker side: wait for the oldest batch and retire it
	bool RetireOldest()
	{
		let c = mCtx;
		let slot = OldestBusy;
		int idx = (mCur - mBusy + Slots * 2) % Slots;
		int64 t0 = Internal.GetTickCountMicro();
		bool ok = c.WaitSlot(idx);
		int64 t1 = Internal.GetTickCountMicro();
		slot.busy = false;
		mBusy--;
		if (!ok) { Fail("wait for the GPU (ubershader)"); return false; }
		double ms;
		if (c.GetSlotGpuTimeMs(idx, out ms)) mGpuMicros += (int64)(ms * 1000.0);
		if (mCompare) Compare(slot.colorAddr, slot.colorBytes, "color"); // GPU result vs the CPU renderer's result in host RDRAM
		else if (!mZeroCopy) CopyBack(slot.colorAddr, slot.colorBytes);
		if (slot.depthWrite)
		{
			if (mCompare) Compare(slot.depthAddr, slot.depthBytes, "depth");
			else if (!mZeroCopy) CopyBack(slot.depthAddr, slot.depthBytes);
		}
		int64 t2 = Internal.GetTickCountMicro();
		mTWait += t1 - t0;
		mTCopyBack += t2 - t1;
		mStatFlushes++;
		if (mStatFlushes >= 300) LogStats();
		return true;
	}

	// worker side: retire everything
	bool ResolveImpl()
	{
		while (mBusy > 0)
			if (!RetireOldest()) return false;
		return true;
	}

	// worker side: retire batches until the build slot is free (it is the oldest one when the ring is full)
	bool RetireUntilFree()
	{
		while (mSlots[mCur].busy && mBusy > 0)
			if (!RetireOldest()) return false;
		return true;
	}

	// fiber side: finish every batch in flight (blocks until the GPU is done)
	public void ResolvePending()
	{
		if (!mReady || mBusy == 0) return;
		int64 t0 = Internal.GetTickCountMicro();
		if (!RunJob(1)) { Log(scope $"GPU RDP failed, falling back to the CPU renderer: {mError}"); mReady = false; }
		mTFiber += Internal.GetTickCountMicro() - t0;
	}

	// Called whenever the RDP has run a chunk of the command list (the RSP is still busy producing the next chunk): start the
	// GPU on what has been collected so far instead of waiting for 256 primitives or Sync_Full, so it overlaps with the RSP.
	public void Kick()
	{
		if (!mZeroCopy || !mReady || mTri.mCount < 64) return; // each flush costs the fiber ~70 us (thread handoff), so not too small
		FlushQueues();
	}

	// does [addr, addr + window) overlap a framebuffer range that a batch in flight writes?
	public bool TouchesPending(uint32 addr, uint32 window)
	{
		for (int i < mBusy)
		{
			let s = mSlots[(mCur - mBusy + i + Slots * 2) % Slots];
			if (addr < s.colorAddr + s.colorBytes && addr + window > s.colorAddr) return true;
			if (s.depthWrite && addr < s.depthAddr + s.depthBytes && addr + window > s.depthAddr) return true;
		}
		return false;
	}

	// a reader (a TMEM load, an RSP DMA) starting at addr is about to run on the CPU: does it read memory the GPU is still writing?
	public void ResolveIfReadTouchesPending(uint32 addr, uint32 window)
	{
		if (mBusy == 0 || !mReady) return;
		if (TouchesPending(addr, window)) ResolvePending();
	}

	// a TMEM load starting at addr: the texture data of one load is well within 64 KiB
	public void ResolveIfLoadTouchesPending(uint32 addr) => ResolveIfReadTouchesPending(addr, 0x10000);

	// timing of the last 300 GPU flushes (wall clock, microseconds per flush) -> console
	int64 mTPrepare, mTRecord, mTSubmit, mTWait, mTCopyBack, mTFiber, mStatFlushes, mStatGpu0, mStatPrims0;
	void LogStats()
	{
		int64 n = mStatFlushes;
		Log(scope $"GPU RDP timing, avg per flush over {n} flushes: prepare/upload {mTPrepare / n} us, record {mTRecord / n} us, submit {mTSubmit / n} us, wait for gpu {mTWait / n} us (gpu {(mGpuMicros - mStatGpu0) / n} us), copy back {mTCopyBack / n} us, fiber blocked {mTFiber / n} us, {(mPrims - mStatPrims0) / n} prims/flush");
		mTPrepare = 0; mTRecord = 0; mTSubmit = 0; mTWait = 0; mTCopyBack = 0; mTFiber = 0; mStatFlushes = 0;
		mStatGpu0 = mGpuMicros;
		mStatPrims0 = mPrims;
	}

	static uint32 Min32(uint32 a, uint32 b) => a < b ? a : b;

	// host RDRAM (or the compare-mode snapshot) -> GPU copy, only [addr, addr + bytes) and the matching hidden bytes
	void UploadRange(uint8* ram, uint8* hidden, uint32 addr, uint32 bytes)
	{
		if (bytes == 0 || addr >= mRamSize) return;
		let dstRam = (uint8*)mCtx.MappedPtr(mRdram);
		let dstHid = (uint8*)mCtx.MappedPtr(mHidden);
		Internal.MemCpy(dstRam + addr, ram + addr, bytes);
		uint32 h0 = addr >> 1;
		uint32 h1 = Min32((addr + bytes + 1) >> 1, mRamSize / 2);
		if (h1 > h0) Internal.MemCpy(dstHid + h0, hidden + h0, h1 - h0);
	}

	// N64_GPU_TRACE=1 prints a line before every group of driver calls (a driver crash leaves the last line behind)
	static void TraceStep(StringView msg)
	{
		Console.WriteLine(scope $"[gpu] {msg}");
		Console.Out.Flush();
	}

	void CopyBack(uint32 addr, uint32 bytes)
	{
		if (bytes == 0) return;
		let ram = (uint8*)mCtx.MappedPtr(mRdram);
		let hid = (uint8*)mCtx.MappedPtr(mHidden);
		Internal.MemCpy(mHostRam + addr, ram + addr, bytes);
		uint32 h0 = addr >> 1;
		uint32 h1 = Min32((addr + bytes + 1) >> 1, mRamSize / 2);
		if (h1 > h0) Internal.MemCpy(mHostHidden + h0, hid + h0, h1 - h0);
	}

	// Differential test: bytes written by the GPU vs the bytes the CPU renderer produced for the same batch.
	void Compare(uint32 addr, uint32 bytes, StringView what)
	{
		if (bytes == 0) return;
		let ram = (uint8*)mCtx.MappedPtr(mRdram);
		int32 bad = 0;
		int32 firstBad = -1;
		for (uint32 i = 0; i < bytes; i++)
		{
			if (ram[addr + i] != mHostRam[addr + i])
			{
				bad++;
				if (firstBad < 0) firstBad = (int32)i;
			}
		}
		mCompared += bytes;
		mMismatch += bad;
		if (bad > 0 && mReportsLeft > 0)
		{
			mReportsLeft--;
			// byte index within the logical big-endian layout: word ^ 3
			uint32 b = addr + (uint32)firstBad;
			Console.WriteLine($"GPU/CPU mismatch in {what} buffer: {bad} of {bytes} bytes differ, first at RDRAM {b:X6} (gpu {ram[b]:X2} cpu {mHostRam[b]:X2}); batch had {mTri.mCount} primitives, {mUploadCount} tmem uploads, fb {mFbAddr:X6} {mFbWidth}x{mFbDeducedHeight} fmt {mFbFmt}, flush #{mFlushes}");
			Console.Out.Flush();
		}
	}

	public void Report()
	{
		Console.WriteLine(scope $"GPU RDP: {mFlushes} flushes, {mPrims} primitives, {mUploadsTotal} tmem uploads, gpu time {mGpuMicros / 1000.0:F1} ms");
		if (mCompare) Console.WriteLine(scope $"GPU RDP compare: {mCompared} bytes compared, {mMismatch} mismatching");
		Console.Out.Flush();
	}
}
