using System;
using SDL3;
using System.IO;
using System.Collections;

namespace BeefEmu.SFC;

// The currently loaded Super Famicom game: owns the Sfc and writes battery saves when it is replaced or closed.
class SfcGame : IGame
{
	public Sfc mSfc;
	public String mRomPath = new .() ~ delete _;
	String mSavePath = new .() ~ delete _;
	public bool mSaveEnabled = true;
	float[] mDrain = new float[8192] ~ delete _;

	public ~this() { Close(); }

	public StringView Name => "Super Famicom";
	public StringView RomPath => mRomPath;
	public bool Loaded => mSfc != null;
	public int32 Width => 512;
	public int32 Height => 448;
	public int32 DefaultScale => 2;
	public int32 AudioChannels => 2;
	public int32 AudioRate => 32040;
	public double FrameMs => (mSfc != null && mSfc.mPal) ? 1000.0 / 50.0070 : 1000.0 / 60.0988;
	public uint32* Pixels => mSfc != null ? &mSfc.mPpu.mFrame[0] : null;

	public bool Accepts(StringView path)
		=> path.EndsWith(".sfc", .OrdinalIgnoreCase) || path.EndsWith(".smc", .OrdinalIgnoreCase)
		|| path.EndsWith(".swc", .OrdinalIgnoreCase) || path.EndsWith(".fig", .OrdinalIgnoreCase);

	public void Close()
	{
		if (mSfc == null) return;
		if (mSaveEnabled) mSfc.mCart.SaveSave(mSavePath);
		delete mSfc;
		mSfc = null;
	}

	public bool Load(StringView path, String error)
	{
		var rom = scope List<uint8>();
		if (File.ReadAll(path, rom) case .Err)
		{
			error.AppendF("cannot read {}", path);
			return false;
		}

		let sfc = new Sfc();
		if (!sfc.LoadRom(rom, error))
		{
			delete sfc;
			return false;
		}

		String sav = scope .();
		Path.ChangeExtension(path, ".sav", sav);
		sfc.mCart.LoadSave(sav);
		sfc.Power(false);

		Close(); // saves the previous game first
		mSfc = sfc;
		mRomPath.Set(path);
		mSavePath.Set(sav);
		return true;
	}

	public void Reset() { if (mSfc != null) mSfc.Power(true); }

	public void SetPad(PadState p)
	{
		let k = mSfc.mPort1.mDevice;
		k.up = p.up; k.down = p.down; k.left = p.left; k.right = p.right;
		k.b = p.b; k.a = p.a; k.x = p.x; k.y = p.y;
		k.l = p.l; k.r = p.r; k.select = p.select; k.start = p.start;
	}

	public void RunFrame() { mSfc.RunFrame(); }

	public int32 DrainAudio(float* buffer, int32 capacity)
	{
		int32 total = 0;
		while (total < capacity)
		{
			int32 want = Math.Min(capacity - total, 8192);
			int n = mSfc.mDsp.Drain(mDrain.CArray(), want);
			if (n == 0) break;
			for (int i < n) buffer[total + i] = mDrain[i];
			total += (int32)n;
			if (n < want) break;
		}
		return total;
	}
}

// Headless run: SFC_PRESS="start:300-310,a:500" holds buttons for frame ranges, SFC_SHOT="600:a.png,900:b.png" saves frames.
static class SfcTools
{
	struct Press { public int button; public int from, to; }
	struct Shot { public int frame; public String path; }

	static bool Button(StringView name, out int idx)
	{
		String[?] names = .("up", "down", "left", "right", "a", "b", "x", "y", "l", "r", "start", "select");
		for (int i < names.Count)
			if (name.Equals(names[i], true)) { idx = i; return true; }
		idx = -1;
		return false;
	}

	public static void SaveShot(Sfc sfc, StringView path)
	{
		SDL_Surface* surf = SDL.SDL_CreateSurfaceFrom(512, 448, .SDL_PIXELFORMAT_ARGB8888, &sfc.mPpu.mFrame[0], 512 * 4);
		SDL.SDL_SavePNG(surf, scope String(path));
		SDL.SDL_DestroySurface(surf);
	}

	public static int RunTest(StringView romPath, int frames, StringView shotPath)
	{
		let game = scope SfcGame();
		game.mSaveEnabled = false;
		String error = scope .();
		if (!game.Load(romPath, error))
		{
			Console.WriteLine($"load failed: {error}");
			return 1;
		}
		let sfc = game.mSfc;
		Console.WriteLine($"SFC: title=\"{sfc.mCart.mTitle}\" board={sfc.mCart.mBoard} rom={sfc.mCart.mRom.mSize} ram={sfc.mCart.mRam.mSize} region={(sfc.mPal ? "PAL" : "NTSC")}");

		var presses = scope List<Press>();
		var shots = scope List<Shot>();
		defer { for (let s in shots) delete s.path; }
		{
			String env = scope .();
			if (Environment.GetEnvironmentVariable("SFC_PRESS", env) case .Ok)
			{
				for (let item in env.Split(','))
				{
					int colon = item.IndexOf(':');
					if (colon < 0) continue;
					Press p = default;
					if (!Button(item.Substring(0, colon), out p.button)) continue;
					var range = item.Substring(colon + 1);
					int dash = range.IndexOf('-');
					if (dash < 0) { p.from = int.Parse(range).GetValueOrDefault(); p.to = p.from; }
					else { p.from = int.Parse(range.Substring(0, dash)).GetValueOrDefault(); p.to = int.Parse(range.Substring(dash + 1)).GetValueOrDefault(); }
					presses.Add(p);
				}
			}
			env.Clear();
			if (Environment.GetEnvironmentVariable("SFC_SHOT", env) case .Ok)
			{
				for (let item in env.Split(','))
				{
					int colon = item.IndexOf(':');
					if (colon < 0) continue;
					Shot s;
					s.frame = int.Parse(item.Substring(0, colon)).GetValueOrDefault();
					s.path = new String(item.Substring(colon + 1));
					shots.Add(s);
				}
			}
		}

		double sumSq = 0; float peak = 0; int64 audioCount = 0;
		bool prof = Environment.GetEnvironmentVariable("SFC_PROF", scope String()) case .Ok;
		sfc.mSched.mProfile = prof;
		var sw = scope System.Diagnostics.Stopwatch();
		sw.Start();
		for (int f = 0; f < frames; f++)
		{
			PadState pad = default;
			for (let p in presses)
			{
				if (f < p.from || f > p.to) continue;
				switch (p.button)
				{
				case 0: pad.up = true;
				case 1: pad.down = true;
				case 2: pad.left = true;
				case 3: pad.right = true;
				case 4: pad.a = true;
				case 5: pad.b = true;
				case 6: pad.x = true;
				case 7: pad.y = true;
				case 8: pad.l = true;
				case 9: pad.r = true;
				case 10: pad.start = true;
				case 11: pad.select = true;
				default: {}
				}
			}
			game.SetPad(pad);
			game.RunFrame();
			{
				float[4096] abuf = ?;
				int32 an;
				while ((an = game.DrainAudio(&abuf[0], 4096)) > 0)
				{
					for (int i < an) { sumSq += (double)abuf[i] * abuf[i]; peak = Math.Max(peak, Math.Abs(abuf[i])); }
					audioCount += an;
					if (an < 4096) break;
				}
			}
			for (let s in shots)
			{
				if (s.frame != f) continue;
				SaveShot(sfc, s.path);
				Console.WriteLine($"shot {s.path} at frame {f}");
			}
		}
		sw.Stop();
		double secs = sw.ElapsedMilliseconds / 1000.0;
		Console.WriteLine($"after {frames} frames: cpu pc={sfc.mCpu.PC.d:X6} smp pc={sfc.mSmp.PC:X4}");
		Console.WriteLine($"audio: {audioCount / 2} stereo samples ({(double)audioCount / 2 / Dsp.kOutRate:F2}s), rms={Math.Sqrt(sumSq / Math.Max(audioCount, 1)):F4} peak={peak:F4}");
		if (prof)
		{
			int64 total = 0;
			for (int i < 16) total += sfc.mSched.mProfTicks[i];
			String[?] names = .("cpu", "smp", "dsp", "ppu", "t4", "t5");
			for (int i < 4) Console.WriteLine($"  {names[i]}: {(double)sfc.mSched.mProfTicks[i] * 100 / total:F1} %");
			Console.WriteLine($"  host: {(double)sfc.mSched.mProfTicks[15] * 100 / total:F1} %, fiber switches: {sfc.mSched.mProfSwitches}");
		}
		Console.WriteLine($"time {secs:F2}s = {frames / Math.Max(secs, 0.001):F1} fps");
		if (shotPath.Length > 0) SaveShot(sfc, shotPath);
		Console.Out.Flush();
		return 0;
	}
}
