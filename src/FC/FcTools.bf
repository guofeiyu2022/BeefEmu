using System;
using System.IO;
using System.Collections;
using SDL3;

namespace BeefEmu.FC;

// Headless tools: blargg $6000 test ROMs, nestest log diff, ares screenshot matching.
static class FcTools
{
	// blargg test ROMs report through $6000: status byte, signature DE B0 61, text from $6004.
	// nestest "automation" mode: start at $C000 and compare every instruction against nestest.log.
	static int32 LogField(StringView line, StringView key, bool hex)
	{
		int idx = line.IndexOf(key);
		if (idx < 0) return -1;
		var s = line.Substring(idx + key.Length);
		int end = 0;
		while (end < s.Length && s[end] != ' ') end++;
		s = s.Substring(0, end);
		if (hex)
		{
			if (int32.Parse(s, .HexNumber) case .Ok(let v)) return v;
		}
		else
		{
			if (int32.Parse(s) case .Ok(let v)) return v;
		}
		return -1;
	}

	public static int RunNestest(Famicom sys, StringView logPath)
	{
		var text = scope String();
		if (File.ReadAllText(logPath, text) case .Err)
		{
			Console.WriteLine($"cannot read {logPath}");
			return 1;
		}

		let cpu = sys.mCpu;
		cpu.mResetPending = false;
		cpu.mInterruptPending = false;
		cpu.PC = 0xC000;
		cpu.S = 0xFD;
		cpu.P = 0x24;
		cpu.mCycles = 7;
		// ares powers RAM up as 0xFF and automation mode skips nestest's own init, so clear the result bytes:
		// anything non-zero afterwards was written by a failing test.
		cpu.mRam.Write(2, 0);
		cpu.mRam.Write(3, 0);

		int32 line = 0;
		for (var l in text.Split('\n'))
		{
			l.Trim();
			if (l.Length < 20) continue;
			line++;

			int32 ePC = 0;
			if (int32.Parse(l.Substring(0, 4), .HexNumber) case .Ok(let v)) ePC = v;
			int32 eA = LogField(l, " A:", true), eX = LogField(l, " X:", true), eY = LogField(l, " Y:", true);
			int32 eP = LogField(l, " P:", true), eS = LogField(l, " SP:", true);
			int32 eC = LogField(l, "CYC:", false);

			bool ok = cpu.PC == ePC && cpu.A == eA && cpu.X == eX && cpu.Y == eY
				&& ((cpu.P | 0x20) == eP) && cpu.S == eS && (int64)cpu.mCycles == eC;
			if (!ok)
			{
				Console.WriteLine($"MISMATCH at log line {line}:");
				Console.WriteLine($"  expected: {l}");
				Console.WriteLine($"  actual:   PC:{cpu.PC:X4} A:{cpu.A:X2} X:{cpu.X:X2} Y:{cpu.Y:X2} P:{(cpu.P | 0x20):X2} SP:{cpu.S:X2} CYC:{cpu.mCycles}");
				return 2;
			}
			cpu.Main();
		}

		// nestest stores its result in $0002 (official opcodes) and $0003 (unofficial); 0 = all passed
		uint8 r2 = sys.mCpu.mRam.Read(2);
		uint8 r3 = sys.mCpu.mRam.Read(3);
		Console.WriteLine($"nestest: {line} instructions matched the log. $0002={r2:X2} $0003={r3:X2}");
		return (r2 == 0 && r3 == 0) ? 0 : 2;
	}

	// Prints the nametable(s) as text. blargg's console fonts map tile index to ASCII, so on-screen
	// test results ("Passed", "Failed #3", ...) become readable without looking at a screenshot.
	static void DumpScreenText(Famicom sys)
	{
		for (uint32 page < 2)
		{
			var lines = scope List<String>();
			bool any = false;
			for (uint32 row < 30)
			{
				var s = scope:: String();
				for (uint32 col < 32)
				{
					uint8 t = sys.mPpu.mCiram.Read(page * 0x400 + row * 32 + col);
					char8 c = (t >= 0x20 && t < 0x7f) ? (char8)t : ' ';
					if (c != ' ') any = true;
					s.Append(c);
				}
				s.TrimEnd();
				lines.Add(s);
			}
			if (!any) continue;
			Console.WriteLine($"--- nametable page {page} ---");
			for (let l in lines) if (!l.IsEmpty) Console.WriteLine(l);
		}
	}

	// Differential test against the real ares: compare every emulated frame with a screenshot that
	// ares wrote with its own "Capture Screenshot" (native 283 x 242 RGB), and report the closest frame.
	public static int RunMatch(Famicom sys, int32 frames, String pngPath, bool autoStart)
	{
		SDL_Surface* loaded = SDL.SDL_LoadPNG(scope String(pngPath));
		if (loaded == null)
		{
			Console.WriteLine($"cannot load {pngPath}");
			return 1;
		}
		SDL_Surface* conv = SDL.SDL_ConvertSurface(loaded, .SDL_PIXELFORMAT_ARGB8888);
		SDL.SDL_DestroySurface(loaded);

		let ppu = sys.mPpu;
		if ((uint32)conv.w != ppu.CanvasWidth || (uint32)conv.h != ppu.CanvasHeight)
		{
			Console.WriteLine($"size mismatch: ares {conv.w}x{conv.h}, mine {ppu.CanvasWidth}x{ppu.CanvasHeight}");
			return 1;
		}
		uint32* px = (uint32*)conv.pixels;
		int32 stride = conv.pitch / 4;

		int32 bestFrame = -1;
		int bestDiff = int.MaxValue;
		int bestFar = 0;
		for (int32 f < frames)
		{
			if (autoStart) sys.mPad1.mStart = (f % 90) < 5;
			sys.RunFrame();

			int diff = 0;
			int far = 0;
			for (int32 y < conv.h)
			{
				for (int32 x < conv.w)
				{
					uint32 a = px[y * stride + x] & 0xffffff;
					uint32 b = ppu.mCanvas[y * 283 + x] & 0xffffff;
					if (a == b) continue;
					diff++;
					int dr = Math.Abs((int)((a >> 16) & 0xff) - (int)((b >> 16) & 0xff));
					int dg = Math.Abs((int)((a >> 8) & 0xff) - (int)((b >> 8) & 0xff));
					int db = Math.Abs((int)(a & 0xff) - (int)(b & 0xff));
					if (Math.Max(dr, Math.Max(dg, db)) > 3) far++;
				}
			}
			if (diff < bestDiff)
			{
				bestDiff = diff;
				bestFrame = f;
				bestFar = far;
			}
			if (diff == 0) break;
		}
		SDL.SDL_DestroySurface(conv);

		int total = (int)(ppu.CanvasWidth * ppu.CanvasHeight);
		if (bestDiff == 0)
			Console.WriteLine($"EXACT match with ares at emulated frame {bestFrame} (0 of {total} pixels differ)");
		else
			Console.WriteLine($"best frame {bestFrame}: {bestDiff} of {total} pixels differ ({bestFar} by more than 3 levels)");
		return bestDiff == 0 ? 0 : 2;
	}

	static void SaveShot(Famicom sys, String path)
	{
		let ppu = sys.mPpu;
		SDL_Surface* surf = SDL.SDL_CreateSurfaceFrom((int32)ppu.mFrameWidth, (int32)ppu.mFrameHeight, .SDL_PIXELFORMAT_ARGB8888, &ppu.mFrame[0], (int32)(ppu.mFrameWidth * 4));
		SDL.SDL_SavePNG(surf, scope String(path));
		SDL.SDL_DestroySurface(surf);
	}

	static void WriteWav(List<float> samples, String path)
	{
		var bytes = scope List<uint8>();
		void Put32(uint32 v) { for (int i < 4) bytes.Add((uint8)(v >> (8 * i))); }
		void Put16(uint16 v) { bytes.Add((uint8)v); bytes.Add((uint8)(v >> 8)); }
		void PutTag(StringView s) { for (let c in s) bytes.Add((uint8)c); }

		uint32 dataLen = (uint32)samples.Count * 2;
		PutTag("RIFF"); Put32(36 + dataLen); PutTag("WAVE");
		PutTag("fmt "); Put32(16); Put16(1); Put16(1); Put32(Apu.kOutRate); Put32(Apu.kOutRate * 2); Put16(2); Put16(16);
		PutTag("data"); Put32(dataLen);
		for (let s in samples)
		{
			float v = Math.Clamp(s, -1.0f, 1.0f);
			Put16((uint16)(int16)(v * 32767.0f));
		}
		File.WriteAll(path, Span<uint8>(bytes.Ptr, bytes.Count));

		double sum = 0;
		float peak = 0;
		for (let s in samples) { sum += (double)s * s; peak = Math.Max(peak, Math.Abs(s)); }
		double rms = samples.Count > 0 ? Math.Sqrt(sum / samples.Count) : 0;
		Console.WriteLine($"audio: {samples.Count} samples ({samples.Count / (double)Apu.kOutRate:F2}s), RMS {rms:F4}, peak {peak:F3}");
	}

	public static int RunTest(Famicom sys, int32 frames, String shotPath, bool autoStart, String wavPath, bool textDump)
	{
		var audio = scope List<float>();
		int32 resetFrame = -1;
		for (int32 f < frames)
		{
			if (autoStart) sys.mPad1.mStart = (f % 90) < 5;
			sys.RunFrame();
			if (wavPath != null)
			{
				audio.AddRange(sys.mApu.mSamples);
				sys.mApu.mSamples.Clear();
			}
			if (sys.mCart.ReadPrg(0x6001, 0) == 0xde && sys.mCart.ReadPrg(0x6002, 0) == 0xb0 && sys.mCart.ReadPrg(0x6003, 0) == 0x61)
			{
				uint8 status = sys.mCart.ReadPrg(0x6000, 0);
				if (status == 0x81)
				{
					// the test wants a reset, but only after waiting at least ~100 ms
					if (resetFrame < 0) resetFrame = f;
					if (f - resetFrame >= 6)
					{
						sys.Power(true);
						resetFrame = -1;
					}
					continue;
				}
				resetFrame = -1;
				if (status < 0x80)
				{
					var text = scope String();
					for (uint32 a = 0x6004; a < 0x8000; a++)
					{
						let c = sys.mCart.ReadPrg(a, 0);
						if (c == 0) break;
						text.Append((char8)c);
					}
					Console.WriteLine($"frame {f}: status ${status:X2}");
					Console.WriteLine(text);
					return status == 0 ? 0 : 2;
				}
			}
		}
		if (shotPath != null) SaveShot(sys, shotPath);
		if (wavPath != null) WriteWav(audio, wavPath);
		if (textDump) DumpScreenText(sys);
		Console.WriteLine($"no result after {frames} frames");
		return 3;
	}
}
