using System;
using System.IO;
using System.Collections;
using SDL3;

namespace BeefEmu.GBA;

// The currently loaded GBA game: owns the Gba and writes battery saves when it is replaced or closed.
class GbaGame : IGame
{
	public Gba mGba;
	public String mRomPath = new .() ~ delete _;
	public String mBiosPath = new .() ~ delete _;
	String mSavePath = new .() ~ delete _;
	String mRtcPath = new .() ~ delete _;
	List<uint8> mBios = new .() ~ delete _;
	float[] mDrain = new float[8192] ~ delete _;

	public ~this() { Close(); }

	public StringView Name => "Game Boy Advance";
	public StringView RomPath => mRomPath;
	public bool Loaded => mGba != null;
	public int32 Width => 240;
	public int32 Height => 160;
	public int32 DefaultScale => 4;
	public int32 AudioChannels => 2;
	public int32 AudioRate => (int32)Apu.kOutRate;
	public double FrameMs => 1000.0 / 59.7275;
	public uint32* Pixels => &mGba.mPpu.mFrame[0];

	public bool Accepts(StringView path) => path.EndsWith(".gba", .OrdinalIgnoreCase);

	// BIOS lookup: --bios, next to the executable (bios/bios.bin, bios.bin), then the repository layout used while developing.
	public static bool FindBios(String result)
	{
		String exePath = scope .();
		Environment.GetExecutableFilePath(exePath);
		String dir = scope .();
		Path.GetDirectoryPath(exePath, dir);
		String[?] candidates = .("bios/bios.bin", "bios.bin", "gba_bios.bin", "../../gba-bios/bios.bin");
		for (let c in candidates)
		{
			String p = scope .();
			Path.InternalCombine(p, dir, c);
			if (File.Exists(p)) { result.Set(p); return true; }
		}
		return false;
	}

	bool EnsureBios(String error)
	{
		if (mBios.Count > 0) return true;
		if (mBiosPath.IsEmpty && !FindBios(mBiosPath))
		{
			error.Append("GBA BIOS not found: put bios/bios.bin next to the executable or pass --bios <file>");
			return false;
		}
		if (File.ReadAll(mBiosPath, mBios) case .Err)
		{
			mBios.Clear();
			error.AppendF("cannot read BIOS {}", mBiosPath);
			return false;
		}
		return true;
	}

	public void Close()
	{
		if (mGba == null) return;
		mGba.mCart.SaveFiles(mSavePath, mRtcPath);
		delete mGba;
		mGba = null;
	}

	public bool Load(StringView path, String error)
	{
		if (!EnsureBios(error)) return false;
		var rom = scope List<uint8>();
		if (File.ReadAll(path, rom) case .Err)
		{
			error.AppendF("cannot read {}", path);
			return false;
		}

		let gba = new Gba();
		if (!gba.mBios.Load(mBios))
		{
			error.Append("BIOS must be exactly 16384 bytes");
			delete gba;
			return false;
		}
		if (!gba.mCart.LoadRom(rom, error))
		{
			delete gba;
			return false;
		}

		String sav = scope .();
		String rtc = scope .();
		Path.ChangeExtension(path, ".sav", sav);
		Path.ChangeExtension(path, ".rtc", rtc);
		gba.mCart.LoadSave(sav);
		gba.mCart.LoadRtc(rtc);
		gba.Power();

		Close(); // saves the previous game first
		mGba = gba;
		mRomPath.Set(path);
		mSavePath.Set(sav);
		mRtcPath.Set(rtc);
		return true;
	}

	public void Reset() { if (mGba != null) mGba.Power(); }
	public void SetPad(PadState p)
	{
		let k = mGba.mKeys;
		k.up = p.up;
		k.down = p.down;
		k.left = p.left;
		k.right = p.right;
		k.b = p.b;
		k.a = p.a;
		k.l = p.l;
		k.r = p.r;
		k.select = p.select;
		k.start = p.start;
	}

	public void RunFrame() { mGba.RunFrame(); }

	public int32 DrainAudio(float* buffer, int32 capacity)
	{
		int32 total = 0;
		while (total < capacity)
		{
			int32 want = Math.Min(capacity - total, 8192);
			int n = mGba.mApu.Drain(mDrain.CArray(), want);
			if (n == 0) break;
			for (int i < n) buffer[total + i] = mDrain[i];
			total += (int32)n;
			if (n < want) break;
		}
		return total;
	}
}

class GbaTestOptions
{
	public int32 frames;
	public String shotPath;
	public bool showRegs, profile, sample;
	public int32 traceFrom = -1, traceCount;
	public uint32 traceR1Lo, traceR1Hi, tracePc, countPc;
}

// Headless run: jsmolka/gba-tests report the failed test number in r12 (0 = pass).
static class GbaTools
{
	static void SaveShot(Gba gba, String path)
	{
		SDL_Surface* surf = SDL.SDL_CreateSurfaceFrom(240, 160, .SDL_PIXELFORMAT_ARGB8888, &gba.mPpu.mFrame[0], 240 * 4);
		SDL.SDL_SavePNG(surf, scope String(path));
		SDL.SDL_DestroySurface(surf);
	}

	public static int RunTest(StringView romPath, String biosPath, GbaTestOptions o)
	{
		var biosPath;
		var bios = scope List<uint8>();
		var rom = scope List<uint8>();
		String found = scope .();
		if (biosPath == null && GbaGame.FindBios(found)) biosPath = found;
		if (biosPath == null) { Console.WriteLine("GBA BIOS not found: put bios/bios.bin next to the executable or pass --bios <file>"); return 1; }
		if (File.ReadAll(biosPath, bios) case .Err) { Console.WriteLine($"cannot read BIOS {biosPath}"); return 1; }
		if (File.ReadAll(romPath, rom) case .Err) { Console.WriteLine($"cannot read ROM {romPath}"); return 1; }

		let gba = new Gba();
		defer delete gba;
		if (!gba.mBios.Load(bios)) { Console.WriteLine("BIOS must be exactly 16384 bytes"); return 1; }
		String error = scope .();
		if (!gba.mCart.LoadRom(rom, error)) { Console.WriteLine($"load failed: {error}"); return 1; }
		{ String info = scope .(); gba.mCart.DescribeSave(info); Console.WriteLine(info); }
		gba.mTraceFrom = o.traceFrom; gba.mTraceLeft = o.traceCount;
		gba.mTracePc = o.tracePc;
		gba.mCountPc = o.countPc;
		if (o.traceR1Lo != 0) { gba.mTraceR1Lo = o.traceR1Lo; gba.mTraceR1Hi = o.traceR1Hi; }
		gba.Power();

		if (o.sample) SamplingProfiler.Start();
		gba.mSched.mProfile = o.profile;
		for (int32 f < o.frames) gba.RunFrame();
		if (o.sample) SamplingProfiler.StopAndReport();
		if (o.profile)
		{
			int64 total = 0;
			for (int i < 16) total += gba.mSched.mProfTicks[i];
			double freq = (double)total / 100.0; // so that ticks / freq is a percentage
			String[?] names = .("player", "cpu", "ppu", "apu", "display", "rtc");
			for (int i < 6) Console.WriteLine($"  {names[i]}: {(double)gba.mSched.mProfTicks[i] / freq:F1} %");
			Console.WriteLine($"  host: {(double)gba.mSched.mProfTicks[15] / freq:F1} %, fiber switches: {gba.mSched.mProfSwitches}");
		}
		Console.WriteLine($"after {o.frames} frames: r12={gba.mCpu.R(12)} pc={gba.mCpu.R(15):X8} cpsr={gba.mCpu.mCpsr.Value:X8}");
		Console.WriteLine($"instructions={gba.mInstrCount} cycles={gba.mCpu.Clock}");
		if (o.showRegs) { String d = scope .(); gba.mCpu.Describe(d); Console.WriteLine(d); for (int r < 16) Console.Write($"r{r}={gba.mCpu.R(r):X8} "); Console.WriteLine(); }
		if (o.shotPath != null) SaveShot(gba, o.shotPath);
		Console.Out.Flush();
		return 0;
	}


}
