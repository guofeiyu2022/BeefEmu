using System;
using System.IO;
using System.Collections;

namespace BeefEmu.N64;

// Headless run for phase 1: boots a ROM through the HLE boot and reports how far the CPU got.
static class N64Tools
{
	static StringView PifStateName(uint32 s)
	{
		switch (s)
		{
		case Pif.Init: return "Init";
		case Pif.WaitLockout: return "WaitLockout";
		case Pif.WaitGetChecksum: return "WaitGetChecksum";
		case Pif.WaitCheckChecksum: return "WaitCheckChecksum";
		case Pif.WaitTerminateBoot: return "WaitTerminateBoot";
		case Pif.Run: return "Run";
		case Pif.Error: return "Error";
		default: return "?";
		}
	}

	static void ParseList(StringView s, List<int> list)
	{
		for (let part in s.Split(','))
			if (int.Parse(part) case .Ok(let v)) list.Add(v);
	}

	public static int RunTest(StringView romPath, int frames)
	{
		{
			// RDP renderer self test (RdpTest.bf): set N64_RDP_TEST=1
			String env = scope .();
			if (Environment.GetEnvironmentVariable("N64_RDP_TEST", env) case .Ok) return RdpTest.Run();
		}
		{
			// RSP interpreter self test (RspTest.bf): set N64_RSP_TEST=1 (N64_RSP_BENCH=1 for a throughput test)
			String env = scope .();
			if (Environment.GetEnvironmentVariable("N64_RSP_TEST", env) case .Ok) return RspTest.Run();
		}
		var rom = scope List<uint8>();
		if (File.ReadAll(romPath, rom) case .Err) { Console.WriteLine($"cannot read ROM {romPath}"); return 1; }

		let sys = new N64System();
		defer delete sys;
		String error = scope .();
		if (!sys.LoadRom(Span<uint8>(rom.Ptr, rom.Count), error)) { Console.WriteLine($"load failed: {error}"); return 1; }
		Console.WriteLine($"ROM: \"{sys.mCart.mTitle}\" id={sys.mCart.mId} region={sys.mCart.mRegion} cic={sys.mCart.mCic} size={sys.mCart.mRomSize}");
		bool useSave = Environment.GetEnvironmentVariable("N64_SAVE", scope String()) case .Ok;
		if (useSave) sys.mCart.LoadSaves(romPath);
		{ String si = scope .(); sys.mCart.DescribeSave(si); Console.WriteLine($"save: {si}"); }
		sys.Power();
		Console.WriteLine($"after HLE boot: PIF state={PifStateName(sys.mPif.mState)} pc={sys.mCpu.Pc:X16}");
		Console.Out.Flush();

		// RDP harness: N64_TAP=f1,f2,.. presses Start (+A) for 4 frames at those frames; N64_SHOT=f1,f2,.. dumps PNGs
		// of the VI output (and the RDP color image) into N64_SHOTDIR (default: current directory).
		List<int> tapFrames = scope .();
		List<int> shotFrames = scope .();
		List<int> traceFrames = scope .();
		String shotDir = scope .(".");
		{
			String e = scope .();
			if (Environment.GetEnvironmentVariable("N64_RDP_TRACE", e) case .Ok) ParseList(e, traceFrames);
			e.Clear();
			if (Environment.GetEnvironmentVariable("N64_TAP", e) case .Ok) ParseList(e, tapFrames);
			e.Clear();
			if (Environment.GetEnvironmentVariable("N64_SHOT", e) case .Ok) ParseList(e, shotFrames);
			e.Clear();
			if (Environment.GetEnvironmentVariable("N64_SHOTDIR", e) case .Ok) { shotDir.Set(e); }
		}

		let sw = scope System.Diagnostics.Stopwatch();
		sw.Start();
		int64 lastRdpMicros = 0;
		for (int f < frames)
		{
			bool pressed = false;
			for (let t in tapFrames) if (f >= t && f < t + 4) pressed = true;
			let pad = sys.GetController(0);
			pad.mPad.start = pressed;
			pad.mPad.a = pressed;
			RdpRenderer.sTrace = traceFrames.Contains(f);
			sys.RunFrame();
			RdpRenderer.sTrace = false;
			if (shotFrames.Contains(f))
			{
				let p = scope String();
				p.AppendF($"{shotDir}/vi_{f:D4}.png");
				RdpDebug.SaveVi(sys, p);
				p.Clear();
				p.AppendF($"{shotDir}/fb_{f:D4}.png");
				RdpDebug.SaveColorImage(sys, 240, p);
				Console.WriteLine($"frame {f}: rdp cost this frame {sys.mRdp.mRenderMicros - lastRdpMicros} us, fb addr={sys.mRdp.mRenderer.mFbAddr:X6} w={sys.mRdp.mRenderer.mFbWidth} fmt={sys.mRdp.mRenderer.mFbFmt}  VI origin={sys.mVi.Origin:X6} depth={sys.mVi.ColorDepth}");
			}
			lastRdpMicros = sys.mRdp.mRenderMicros;
		}
		sw.Stop();
		double secs = (double)sw.ElapsedMilliseconds / 1000.0;

		uint32 entry = sys.mCart.RomWord(8);
		Console.WriteLine($"after {frames} frames ({secs:F2} s): PIF state={PifStateName(sys.mPif.mState)}");
		Console.WriteLine($"CPU pc={sys.mCpu.Pc:X16}  header entry point={entry:X8}  reached entry: {sys.mEntryReached}");
		if (sys.mEntryReached) Console.WriteLine($"  entry reached at pc={sys.mEntryPc:X8} after {sys.mEntrySync} synchronizations");

		// IPL3 copies ROM[0x1000..] to the entry point; compare the first 64 words
		uint32 rdramAddr = (sys.mEntryReached ? sys.mEntryPc : entry) & 0x1fff'ffff;
		int same = 0;
		for (uint32 i < 64)
			if ((uint32)sys.mRdram.RawRead(Sz.Word, rdramAddr + i * 4) == sys.mCart.RomWord(0x1000 + i * 4)) same++;
		Console.WriteLine($"RDRAM @{rdramAddr:X8} matches ROM+0x1000 for {same}/64 words; RDRAM map identity={sys.mRdram.mMapIdentity}");

		Console.WriteLine($"synchronizations={sys.mSyncCount} (instruction proxy)  unusual diagnostics={sys.mUnusualCount}");
		Console.WriteLine($"MI intr=0x{sys.mMi.IntrBits():X2} mask=0x{sys.mMi.MaskBits():X2}  VI frames={sys.mVi.mFrames} interrupts={sys.mVi.mIntRaised} active={sys.mVi.Active} depth={sys.mVi.ColorDepth} origin={sys.mVi.Origin:X6}");
		Console.WriteLine($"RSP halted={sys.mRsp.mHalted} broken={sys.mRsp.mBroken}  RDP commands={sys.mRdp.mCommandsSeen} syncFull={sys.mRdp.mSyncFullSeen}  AI samples={sys.mAi.mSamples}");
		let rsp = sys.mRsp;
		Console.WriteLine($"RSP: started {rsp.mStartCount}x  instructions={rsp.mInstrCount} cycles={rsp.mCycleCount} breaks={rsp.mBreakCount} DMAs={rsp.mDmaCount}  invalid ops={rsp.mInvalidCount} (first pc={rsp.mInvalidFirstPc:X3} op={rsp.mInvalidFirstOp:X8}) special-invalid={rsp.mSpecialInvalidCount}  MTC0->DPC={rsp.mDpcWrites}  tasks by type: gfx={rsp.mTaskTypes[1]} audio={rsp.mTaskTypes[2]} other={rsp.mTaskTypes[0] + rsp.mTaskTypes[3] + rsp.mTaskTypes[4] + rsp.mTaskTypes[5] + rsp.mTaskTypes[6] + rsp.mTaskTypes[7]}");
		{
			let r = sys.mRdp.mRenderer;
			Console.WriteLine($"RDP: render time total {sys.mRdp.mRenderMicros / 1000} ms ({sys.mRdp.mRenderMicros / frames} us/frame avg), triangles={r.mTriangles} rects={r.mRects} pixels={r.mPixelsShaded} tmem loads={r.mLoads}");
			String ops = scope .();
			for (int i < 64) if (r.mOpCounts[i] != 0) ops.AppendF($" {i:X2}:{r.mOpCounts[i]}");
			Console.WriteLine($"RDP opcodes:{ops}");
			String un = scope .();
			for (int i < 16) if (r.mUnsupported[i] != 0) un.AppendF($" #{i}:{r.mUnsupported[i]}");
			Console.WriteLine($"RDP unsupported/early-outs:{un}");
		}
		if (useSave) sys.mCart.SaveFiles();
		Console.Out.Flush();
		return 0;
	}
}
