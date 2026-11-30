// Debug helpers for the RDP: PNG dumps of the VI output and of the RDP color image.
using System;
using System.IO;
using SDL3;

namespace BeefEmu.N64;

static class RdpDebug
{
	static void SavePng(uint32* pixels, int32 w, int32 h, StringView path)
	{
		SDL_Surface* surf = SDL.SDL_CreateSurfaceFrom(w, h, .SDL_PIXELFORMAT_ARGB8888, pixels, w * 4);
		let p = scope String(path);
		SDL.SDL_SavePNG(surf, scope String(p));
		SDL.SDL_DestroySurface(surf);
	}

	public static void SaveVi(N64System sys, StringView path)
	{
		let f = sys.mVi.mOutScale; // with the GPU renderer's internal upscaling the picture is F times larger
		if (f > 1) SavePng(sys.mVi.mHiPixels, (int32)Vi.Width * f, sys.mVi.mHeight * f, path);
		else SavePng(sys.mVi.mPixels, Vi.Width, sys.mVi.mHeight, path);
	}

	// Reads the RDP's current color image straight from RDRAM (so VI bugs and RDP bugs can be told apart)
	public static void SaveColorImage(N64System sys, int32 height, StringView path)
	{
		let r = sys.mRdp.mRenderer;
		int32 w = (int32)r.mFbWidth;
		if (w <= 0 || w > 1024) return;
		let pixels = new uint32[w * height]*;
		defer delete pixels;
		let ram = sys.mRdram;
		for (int32 y < height)
		{
			for (int32 x < w)
			{
				uint32 argb = 0xff000000;
				switch (r.mFbFmt)
				{
				case RdpC.Fb5551:
					{
						uint32 a = r.mFbAddr + (uint32)(y * w + x) * 2;
						uint32 d = (uint32)ram.RawRead(Sz.Half, a);
						uint32 rr = (d >> 11) & 31, g = (d >> 6) & 31, b = (d >> 1) & 31;
						argb |= ((rr << 3 | rr >> 2) << 16) | ((g << 3 | g >> 2) << 8) | (b << 3 | b >> 2);
					}
				case RdpC.Fb8888:
					{
						uint32 a = r.mFbAddr + (uint32)(y * w + x) * 4;
						uint32 d = (uint32)ram.RawRead(Sz.Word, a);
						argb |= d >> 8;
					}
				case RdpC.FbI8:
					{
						uint32 a = r.mFbAddr + (uint32)(y * w + x);
						uint32 d = (uint32)ram.RawRead(Sz.Byte, a);
						argb |= d << 16 | d << 8 | d;
					}
				default:
				}
				pixels[y * w + x] = argb;
			}
		}
		SavePng(pixels, w, height, path);
	}
}
