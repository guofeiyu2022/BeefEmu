using System;
using System.IO;
using System.Collections;
using System.Threading;
using BeefEmu.Vk;

namespace BeefEmu;

// xBR on the GPU: the picture of any core is uploaded, enlarged k times by the compute shader tools/xbr.comp
// (dist/shaders/xbr.spv) on a Vulkan device of its own and read back. The xBR-lv2 algorithm is derived from Hyllian's
// shader (MIT license, Copyright (C) 2011-2016 Hyllian; see LICENSE-xbr.txt). It is meant for small pictures, so the
// round trip is cheap; when Vulkan or the shader is not available `Ready` stays false and the frontend uses CPU Scale2x.
class GpuXbr
{
	const int MaxInPixels = 640 * 480;
	const int MaxK = 4;

	VkContext mCtx;
	public bool Ready;
	public String Error = new .() ~ delete _;
	VkBuffer mIn, mOut, mRead;
	VkHandle mLayout, mPool, mSet, mModule;
	VkPipe mPipe;

	System.Threading.Thread mWorker;
	WaitEvent mJobEvt = new .() ~ delete _;
	WaitEvent mDoneEvt = new .() ~ delete _;
	bool mQuit;
	bool mJobOk;
	int32 mJobKind; // 0 = create everything, 1 = enlarge
	uint32* mSrc;
	uint32* mDst;
	int32 mW, mH, mK;

	void WorkerMain()
	{
		while (true)
		{
			mJobEvt.WaitFor();
			if (mQuit) return;
			mJobOk = mJobKind == 0 ? InitImpl() : RunImpl();
			mDoneEvt.Set();
		}
	}

	bool RunJob(int32 kind)
	{
		if (mWorker == null)
		{
			// the Vulkan driver needs more stack than the main thread's default
			mWorker = new System.Threading.Thread(new => WorkerMain, 32 * 1024 * 1024);
			mWorker.Start(false);
		}
		mJobKind = kind;
		mJobEvt.Set();
		mDoneEvt.WaitFor();
		return mJobOk;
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
		if (mCtx != null) { mCtx.Destroy(); delete mCtx; }
	}

	public bool Init()
	{
		Ready = RunJob(0);
		if (!Ready) Console.WriteLine(scope $"GPU xBR unavailable: {Error}");
		Console.Out.Flush();
		return Ready;
	}

	bool Fail(StringView what)
	{
		Error.Clear();
		Error.Append(what);
		if (mCtx != null && !mCtx.Error.IsEmpty) { Error.Append(": "); Error.Append(mCtx.Error); }
		return false;
	}

	bool InitImpl()
	{
		String exe = scope .();
		Environment.GetExecutableFilePath(exe);
		String dir = scope .();
		Path.GetDirectoryPath(exe, dir);
		String path = scope .();
		Path.InternalCombine(path, dir, "shaders/xbr.spv");
		var data = scope List<uint8>();
		bool readOk = !(File.ReadAll(path, data) case .Err);
		if (!readOk || data.Count < 100 || (data.Count & 3) != 0) return Fail("shaders/xbr.spv not found");

		mCtx = new VkContext();
		if (!mCtx.Init(false)) return Fail("Vulkan init");
		String why = scope .();
		let di = mCtx.PickDevice(why);
		if (di == null) return Fail("no usable Vulkan device");
		if (!mCtx.CreateDevice(di)) return Fail("vkCreateDevice");

		let c = mCtx;
		uint64 inBytes = (uint64)MaxInPixels * 4;
		uint64 outBytes = inBytes * (MaxK * MaxK);
		mIn = c.CreateBuffer(inBytes, VkConst.BUF_STORAGE, .Upload, "xbr-in");
		mOut = c.CreateBuffer(outBytes, VkConst.BUF_STORAGE | VkConst.BUF_TRANSFER_SRC, .Device, "xbr-out");
		mRead = c.CreateBuffer(outBytes, VkConst.BUF_TRANSFER_DST, .Readback, "xbr-readback");
		if (mIn == null || mOut == null || mRead == null) return Fail("buffers");

		const uint32 S = VkConst.DESC_STORAGE_BUFFER;
		uint32[2] types = .(S, S);
		if (!c.CreateSetLayout(&types[0], 2, out mLayout)) return Fail("descriptor set layout");
		if (!c.CreateDescriptorPool(1, 2, 1, out mPool)) return Fail("descriptor pool");
		if (!c.AllocateSet(mPool, mLayout, out mSet)) return Fail("descriptor set");
		c.WriteBinding(mSet, 0, S, mIn, 0, mIn.size);
		c.WriteBinding(mSet, 1, S, mOut, 0, mOut.size);
		if (!c.CreateShaderModule((uint32*)data.Ptr, data.Count / 4, out mModule)) return Fail("shader");
		VkHandle[1] sets = .(mLayout);
		mPipe = c.CreateComputePipeline(mModule, &sets[0], 1, 16, null, 0, "xbr");
		if (mPipe == null) return Fail("pipeline");
		Console.WriteLine(scope $"GPU xBR: using {di.name}");
		return true;
	}

	// src: w * h pixels (0xAARRGGBB), dst receives (w * k) * (h * k) pixels. False when it cannot be done (the caller falls back).
	public bool Enlarge(uint32* src, int32 w, int32 h, int32 k, uint32* dst)
	{
		if (!Ready || k < 2 || k > MaxK || w < 1 || h < 1 || (int64)w * h > MaxInPixels) return false;
		mSrc = src; mDst = dst; mW = w; mH = h; mK = k;
		if (!RunJob(1))
		{
			Console.WriteLine(scope $"GPU xBR failed, using Scale2x: {Error}");
			Console.Out.Flush();
			Ready = false;
			return false;
		}
		return true;
	}

	bool RunImpl()
	{
		let c = mCtx;
		uint64 inBytes = (uint64)mW * (uint64)mH * 4;
		uint64 outBytes = inBytes * (uint64)(mK * mK);
		c.Write(mIn, mSrc, inBytes);
		c.Slot = 0;
		if (!c.BeginCommands()) return Fail("begin commands");
		VkHandle[1] sets = .(mSet);
		c.CmdBind(mPipe, &sets[0], 1);
		int32[4] push = .(mW, mH, mK, 0);
		c.CmdPush(mPipe, &push[0], 16);
		c.CmdDispatch((uint32)((mW * mK + 7) / 8), (uint32)((mH * mK + 7) / 8));
		c.CmdBarrier(VkConst.PIPE_COMPUTE_SHADER, VkConst.ACCESS_SHADER_WRITE, VkConst.PIPE_TRANSFER, VkConst.ACCESS_TRANSFER_READ);
		c.CmdCopy(mOut, mRead, outBytes);
		c.CmdBarrier(VkConst.PIPE_TRANSFER, VkConst.ACCESS_TRANSFER_WRITE, VkConst.PIPE_HOST, VkConst.ACCESS_HOST_READ);
		if (!c.SubmitAndWait()) return Fail("submit");
		Internal.MemCpy(mDst, c.MappedPtr(mRead), (int)outBytes);
		return true;
	}
}
