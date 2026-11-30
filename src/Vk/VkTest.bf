// `BeefEmu --vktest`: self-check of the Vulkan compute wrapper (stage 1 of the N64 RDP acceleration layer).
//   1. struct layout self-check (sizeof of the hand-declared structs vs. the sizes fixed by the Vulkan ABI)
//   2. loader / instance / physical device enumeration with the ParaLLEl-RDP relevant feature table
//   3. compute smoke test (spec constant + push constant + storage buffers), verified element by element
//   4. 16-bit / 8-bit storage buffer test (the minimum ParaLLEl-RDP needs)
// Environment: VK_DEVICE=<index> picks the device, VK_VALIDATE=1 enables VK_LAYER_KHRONOS_validation if installed.
// Exit code: 0 when everything that could run passed (including "no Vulkan device"), 1 on any failure.
using System;
using System.Collections;
using System.Diagnostics;
using System.IO;

namespace BeefEmu.Vk;

static class VkTest
{
	static int sFailures = 0;
	static int sPasses = 0;
	static List<String> sNotTested = new .() ~ DeleteContainerAndItems!(_);

	static void Row(StringView name, bool v, StringView note = "")
	{
		String s = scope .();
		s.Append("    ");
		s.Append(name);
		s.PadRight(52);
		s.Append(v ? "yes" : "no ");
		if (!note.IsEmpty) { s.Append("   "); s.Append(note); }
		Out(s);
	}

	static void RowInfo(StringView name, StringView value)
	{
		String s = scope .();
		s.Append("    ");
		s.Append(name);
		s.PadRight(52);
		s.Append(value);
		Out(s);
	}

	// Every line goes to the console and is appended to vktest.txt next to the executable, flushed immediately:
	// a driver crash must not lose the lines printed before it.
	static String sLogPath = new .() ~ delete _;

	static void Out(StringView s)
	{
		Console.WriteLine(s);
		Console.Out.Flush();
		if (sLogPath.IsEmpty)
		{
			String exe = scope .();
			Environment.GetExecutableFilePath(exe);
			Path.GetDirectoryPath(exe, sLogPath);
			sLogPath.Append("/vktest.txt");
			File.Delete(sLogPath);
		}
		var fs = scope FileStream();
		if (fs.Open(sLogPath, .Append, .Write, .ReadWrite) case .Ok)
		{
			fs.TryWrite(Span<uint8>((uint8*)s.Ptr, s.Length));
			fs.TryWrite(Span<uint8>((uint8*)"\r\n", 2));
		}
	}

	static void LogStep(StringView msg)
	{
		Out(scope $"[step] {msg}");
	}

	static void NotTested(StringView what)
	{
		sNotTested.Add(new String(what));
	}

	// ---- 1. layout ----------------------------------------------------------------------------------------

	static bool LayoutCheck()
	{
		int bad = 0;
		void Chk(StringView name, int actual, int expected)
		{
			if (actual != expected)
			{
				Out(scope $"  LAYOUT MISMATCH {name}: sizeof = {actual}, Vulkan ABI says {expected}");
				bad++;
			}
		}
		Chk("VkPhysicalDeviceLimits", sizeof(VkPhysicalDeviceLimits), 504);
		Chk("VkPhysicalDeviceSparseProperties", sizeof(VkPhysicalDeviceSparseProperties), 20);
		Chk("VkPhysicalDeviceProperties", sizeof(VkPhysicalDeviceProperties), 824);
		Chk("VkPhysicalDeviceFeatures", sizeof(VkPhysicalDeviceFeatures), 220);
		Chk("VkPhysicalDeviceMemoryProperties", sizeof(VkPhysicalDeviceMemoryProperties), 520);
		Chk("VkMemoryType", sizeof(VkMemoryType), 8);
		Chk("VkMemoryHeap", sizeof(VkMemoryHeap), 16);
		Chk("VkQueueFamilyProperties", sizeof(VkQueueFamilyProperties), 24);
		Chk("VkExtensionProperties", sizeof(VkExtensionProperties), 260);
		Chk("VkLayerProperties", sizeof(VkLayerProperties), 520);
		Chk("VkApplicationInfo", sizeof(VkApplicationInfo), 48);
		Chk("VkInstanceCreateInfo", sizeof(VkInstanceCreateInfo), 64);
		Chk("VkDeviceQueueCreateInfo", sizeof(VkDeviceQueueCreateInfo), 40);
		Chk("VkDeviceCreateInfo", sizeof(VkDeviceCreateInfo), 72);
		Chk("VkPhysicalDeviceFeatures2", sizeof(VkPhysicalDeviceFeatures2), 240);
		Chk("VkPhysicalDeviceProperties2", sizeof(VkPhysicalDeviceProperties2), 840);
		Chk("VkPhysicalDeviceSubgroupProperties", sizeof(VkPhysicalDeviceSubgroupProperties), 32);
		Chk("VkPhysicalDevice16BitStorageFeatures", sizeof(VkPhysicalDevice16BitStorageFeatures), 32);
		Chk("VkPhysicalDevice8BitStorageFeatures", sizeof(VkPhysicalDevice8BitStorageFeatures), 32);
		Chk("VkPhysicalDeviceShaderFloat16Int8Features", sizeof(VkPhysicalDeviceShaderFloat16Int8Features), 24);
		Chk("VkPhysicalDeviceTimelineSemaphoreFeatures", sizeof(VkPhysicalDeviceTimelineSemaphoreFeatures), 24);
		Chk("VkPhysicalDeviceSubgroupSizeControlFeatures", sizeof(VkPhysicalDeviceSubgroupSizeControlFeatures), 24);
		Chk("VkPhysicalDeviceSubgroupSizeControlProperties", sizeof(VkPhysicalDeviceSubgroupSizeControlProperties), 32);
		Chk("VkPhysicalDeviceDriverProperties", sizeof(VkPhysicalDeviceDriverProperties), 536);
		Chk("VkPhysicalDeviceExternalMemoryHostProperties", sizeof(VkPhysicalDeviceExternalMemoryHostProperties), 24);
		Chk("VkBufferCreateInfo", sizeof(VkBufferCreateInfo), 56);
		Chk("VkMemoryRequirements", sizeof(VkMemoryRequirements), 24);
		Chk("VkMemoryAllocateInfo", sizeof(VkMemoryAllocateInfo), 32);
		Chk("VkMappedMemoryRange", sizeof(VkMappedMemoryRange), 40);
		Chk("VkShaderModuleCreateInfo", sizeof(VkShaderModuleCreateInfo), 40);
		Chk("VkDescriptorSetLayoutBinding", sizeof(VkDescriptorSetLayoutBinding), 24);
		Chk("VkDescriptorSetLayoutCreateInfo", sizeof(VkDescriptorSetLayoutCreateInfo), 32);
		Chk("VkPushConstantRange", sizeof(VkPushConstantRange), 12);
		Chk("VkPipelineLayoutCreateInfo", sizeof(VkPipelineLayoutCreateInfo), 48);
		Chk("VkSpecializationMapEntry", sizeof(VkSpecializationMapEntry), 16);
		Chk("VkSpecializationInfo", sizeof(VkSpecializationInfo), 32);
		Chk("VkPipelineShaderStageCreateInfo", sizeof(VkPipelineShaderStageCreateInfo), 48);
		Chk("VkComputePipelineCreateInfo", sizeof(VkComputePipelineCreateInfo), 96);
		Chk("VkDescriptorPoolSize", sizeof(VkDescriptorPoolSize), 8);
		Chk("VkDescriptorPoolCreateInfo", sizeof(VkDescriptorPoolCreateInfo), 40);
		Chk("VkDescriptorSetAllocateInfo", sizeof(VkDescriptorSetAllocateInfo), 40);
		Chk("VkDescriptorBufferInfo", sizeof(VkDescriptorBufferInfo), 24);
		Chk("VkWriteDescriptorSet", sizeof(VkWriteDescriptorSet), 64);
		Chk("VkCommandPoolCreateInfo", sizeof(VkCommandPoolCreateInfo), 24);
		Chk("VkCommandBufferAllocateInfo", sizeof(VkCommandBufferAllocateInfo), 32);
		Chk("VkCommandBufferBeginInfo", sizeof(VkCommandBufferBeginInfo), 32);
		Chk("VkSubmitInfo", sizeof(VkSubmitInfo), 72);
		Chk("VkFenceCreateInfo", sizeof(VkFenceCreateInfo), 24);
		Chk("VkQueryPoolCreateInfo", sizeof(VkQueryPoolCreateInfo), 32);
		Chk("VkMemoryBarrier", sizeof(VkMemoryBarrier), 24);
		Chk("VkBufferCopy", sizeof(VkBufferCopy), 24);
		Chk("VkDebugUtilsMessengerCreateInfoEXT", sizeof(VkDebugUtilsMessengerCreateInfoEXT), 48);
		Chk("VkDebugUtilsMessengerCallbackDataEXT", sizeof(VkDebugUtilsMessengerCallbackDataEXT), 96);
		return bad == 0;
	}

	// ---- 2. device report ---------------------------------------------------------------------------------

	static void Mb(String s, uint64 mb) { s.AppendF("{} MiB", mb); }

	static void PrintDevice(VkDeviceInfo d, bool selected)
	{
		let p = ref d.props;
		String ver = scope .();
		VkConst.AppendVersion(ver, p.apiVersion);
		Out(scope $"  [{d.index}]{(selected ? " *" : "  ")} {d.name}");
		Out(scope $"      type {VkConst.DeviceTypeName(p.deviceType)}, Vulkan API {ver}, driver version 0x{p.driverVersion:X8}, vendor 0x{p.vendorID:X4}, device 0x{p.deviceID:X4}");
		if (!d.driverName.IsEmpty) Out(scope $"      driver: {d.driverName} {d.driverInfo} (driverID {d.driverId})");
		if (!d.Usable)
			Out("      NOT USABLE: needs Vulkan >= 1.1 and a compute queue");
		Out(scope $"      queue families: {d.queueFamilies.Count}");
		for (int i < d.queueFamilies.Count)
		{
			let q = d.queueFamilies[i];
			String f = scope .();
			if ((q.queueFlags & VkConst.QUEUE_GRAPHICS) != 0) f.Append("graphics ");
			if ((q.queueFlags & VkConst.QUEUE_COMPUTE) != 0) f.Append("compute ");
			if ((q.queueFlags & VkConst.QUEUE_TRANSFER) != 0) f.Append("transfer ");
			if ((q.queueFlags & VkConst.QUEUE_SPARSE_BINDING) != 0) f.Append("sparse ");
			Out(scope $"        #{i}: {f}x{q.queueCount}, timestamp bits {q.timestampValidBits}{(i == d.computeFamily ? "   <- compute queue used" : "")}");
		}
		uint64 dl, dlHost;
		d.DeviceLocalHeapMB(out dl, out dlHost);
		String mem = scope .();
		Mb(mem, dl);
		mem.Append(" device-local");
		if (dlHost > 0) { mem.Append(", largest host-visible device-local type: "); Mb(mem, dlHost); mem.Append(" (BAR / unified memory)"); }
		Out(scope $"      memory: {mem}");

		Out("      ParaLLEl-RDP relevant features (yes/no):");
		let lim = ref p.limits;
		Row("Vulkan API >= 1.1", p.apiVersion >= VkConst.API_VERSION_1_1, "required");
		Row("compute queue", d.computeFamily >= 0, "required");
		Row("graphics+compute queue family (VI fragment passes)", d.computeFamilyHasGraphics, "needed by the unported VI pipeline");
		Row("storageBuffer16BitAccess", d.storageBuffer16, "REQUIRED (rdp_renderer.cpp init_caps)");
		Row("storageBuffer8BitAccess (VK_KHR_8bit_storage)", d.storageBuffer8, "REQUIRED (rdp_renderer.cpp init_caps)");
		Row("shaderInt16", d.shaderInt16, "optional: SMALL_TYPES shader variants");
		Row("shaderInt8 (VK_KHR_shader_float16_int8)", d.shaderInt8, "optional: SMALL_TYPES shader variants");
		Row("shaderInt64", d.shaderInt64, "enabled by ParaLLEl if present, shaders do not need it");
		Row("subgroup basic+vote+ballot+arithmetic in compute", d.SubgroupAll, "optional: subgroup shader variants");
		RowInfo("  subgroupSize / supported ops (bitmask)", scope $"{d.subgroupSize} / 0x{d.subgroupOps:X}");
		Row("VK_EXT_subgroup_size_control", d.extSubgroupSizeControl, "optional: tile binning wants subgroup size 32");
		if (d.extSubgroupSizeControl)
			RowInfo("  subgroupSizeControl / computeFullSubgroups / min..max", scope $"{d.subgroupSizeControl} / {d.computeFullSubgroups} / {d.minSubgroupSize}..{d.maxSubgroupSize}");
		Row("VK_EXT_external_memory_host", d.extExternalMemoryHost, "optional: zero-copy RDRAM import");
		if (d.extExternalMemoryHost)
			RowInfo("  minImportedHostPointerAlignment", scope $"{d.minImportedHostPointerAlignment}");
		Row("VK_KHR_driver_properties", d.extDriverProperties, "optional: driver workarounds");
		Row("timelineSemaphore", d.timelineSemaphore, "optional");
		Row("fragmentStoresAndAtomics", d.features.f[VkConst.FEAT_FRAGMENT_STORES_AND_ATOMICS] != 0, "informational");
		Row("maxPushConstantsSize >= 128", lim.maxPushConstantsSize >= 128, scope $"= {lim.maxPushConstantsSize}");
		Row("maxBoundDescriptorSets >= 4", lim.maxBoundDescriptorSets >= 4, scope $"= {lim.maxBoundDescriptorSets}");
		RowInfo("  maxPerStageDescriptorStorageBuffers", scope $"{lim.maxPerStageDescriptorStorageBuffers}");
		RowInfo("  maxStorageBufferRange", scope $"{lim.maxStorageBufferRange}");
		RowInfo("  maxComputeWorkGroupInvocations / size[0]", scope $"{lim.maxComputeWorkGroupInvocations} / {lim.maxComputeWorkGroupSize[0]}");
		RowInfo("  maxComputeSharedMemorySize", scope $"{lim.maxComputeSharedMemorySize}");
		RowInfo("  timestampPeriod (ns/tick)", scope $"{lim.timestampPeriod}");
		RowInfo("  nonCoherentAtomSize / minStorageBufferOffsetAlignment", scope $"{lim.nonCoherentAtomSize} / {lim.minStorageBufferOffsetAlignment}");
		Row("=> meets the ParaLLEl-RDP hard minimum", d.MeetsParallelRdpMinimum);
		Out(scope $"      extensions: {d.extensions.Count} reported");
	}

	// ---- 3. compute tests ---------------------------------------------------------------------------------

	static bool Fail(VkContext ctx, StringView what)
	{
		Out(scope $"    FAIL: {what}: {ctx.Error}");
		sFailures++;
		return false;
	}

	// out[i] = in[i] * 3 + 1 for i < count, all other elements must keep the sentinel
	static bool RunScale(VkContext ctx, uint32 workgroup, uint32 count)
	{
		const uint32 N = 65536;
		const uint32 Sentinel = 0xCDCDCDCD;
		Out(scope $"  scale test: {N} uint elements, push constant count = {count}, workgroup size (spec constant 0) = {workgroup}");

		VkHandle module;
		if (!ctx.CreateShaderModule(&VkShaders.ScaleWords[0], VkShaders.ScaleWords.Count, out module)) return Fail(ctx, "shader module");
		uint32[2] types = .(VkConst.DESC_STORAGE_BUFFER, VkConst.DESC_STORAGE_BUFFER);
		VkHandle setLayout;
		if (!ctx.CreateSetLayout(&types[0], 2, out setLayout)) return Fail(ctx, "descriptor set layout");
		VkSpec[1] spec = .(VkSpec(0, workgroup));
		VkPipe pipe = ctx.CreateComputePipeline(module, &setLayout, 1, 4, &spec[0], 1, "scale");
		if (pipe == null) return Fail(ctx, "compute pipeline");

		let stage = ctx.CreateBuffer(N * 4, VkConst.BUF_TRANSFER_SRC, .Upload, "stage");
		let devIn = ctx.CreateBuffer(N * 4, VkConst.BUF_STORAGE | VkConst.BUF_TRANSFER_DST, .Device, "devIn");
		let devOut = ctx.CreateBuffer(N * 4, VkConst.BUF_STORAGE | VkConst.BUF_TRANSFER_SRC | VkConst.BUF_TRANSFER_DST, .Device, "devOut");
		let back = ctx.CreateBuffer(N * 4, VkConst.BUF_TRANSFER_DST, .Readback, "readback");
		if (stage == null || devIn == null || devOut == null || back == null) return Fail(ctx, "buffer creation");

		uint32[] input = new uint32[N];
		defer delete input;
		for (uint32 i < N) input[i] = i * 2654435761U + 12345;
		if (!ctx.Write(stage, input.CArray(), N * 4)) return Fail(ctx, "upload");

		VkHandle pool;
		if (!ctx.CreateDescriptorPool(1, 2, 0, out pool)) return Fail(ctx, "descriptor pool");
		VkHandle set;
		if (!ctx.AllocateSet(pool, setLayout, out set)) return Fail(ctx, "descriptor set");
		VkBuffer[2] binds = .(devIn, devOut);
		ctx.WriteStorageBuffers(set, 0, &binds[0], 2);

		uint32 groups = (count + workgroup - 1) / workgroup;
		if (!ctx.BeginCommands()) return Fail(ctx, "begin commands");
		ctx.CmdCopy(stage, devIn, N * 4);
		ctx.CmdFill(devOut, Sentinel);
		ctx.CmdBarrier(VkConst.PIPE_TRANSFER, VkConst.ACCESS_TRANSFER_WRITE, VkConst.PIPE_COMPUTE_SHADER, VkConst.ACCESS_SHADER_READ | VkConst.ACCESS_SHADER_WRITE);
		ctx.CmdTimestamp(0, VkConst.PIPE_COMPUTE_SHADER);
		ctx.CmdBind(pipe, &set, 1);
		uint32 pc = count;
		ctx.CmdPush(pipe, &pc, 4);
		ctx.CmdDispatch(groups);
		ctx.CmdTimestamp(1, VkConst.PIPE_COMPUTE_SHADER);
		ctx.CmdBarrier(VkConst.PIPE_COMPUTE_SHADER, VkConst.ACCESS_SHADER_WRITE, VkConst.PIPE_TRANSFER, VkConst.ACCESS_TRANSFER_READ);
		ctx.CmdCopy(devOut, back, N * 4);
		ctx.CmdBarrier(VkConst.PIPE_TRANSFER, VkConst.ACCESS_TRANSFER_WRITE, VkConst.PIPE_HOST, VkConst.ACCESS_HOST_READ);
		let sw = scope Stopwatch();
		sw.Start();
		if (!ctx.SubmitAndWait()) return Fail(ctx, "submit");
		sw.Stop();

		uint32[] output = new uint32[N];
		defer delete output;
		if (!ctx.Read(back, output.CArray(), N * 4)) return Fail(ctx, "readback");
		int bad = 0;
		for (uint32 i < N)
		{
			uint32 expect = i < count ? input[i] * 3 + 1 : Sentinel;
			if (output[i] != expect)
			{
				if (bad < 4) Out(scope $"    mismatch at [{i}]: got 0x{output[i]:X8}, expected 0x{expect:X8}");
				bad++;
			}
		}
		double gpuMs;
		String gpu = scope .();
		if (ctx.GetGpuTimeMs(out gpuMs)) gpu.AppendF("{:F4} ms", gpuMs); else gpu.Append("n/a (no timestamps)");
		if (bad == 0)
		{
			Out(scope $"    PASS  all {N} elements verified; GPU time {gpu}, submit+wait {sw.ElapsedMicroseconds} us");
			sPasses++;
			return true;
		}
		Out(scope $"    FAIL  {bad} of {N} elements wrong; GPU time {gpu}");
		sFailures++;
		return false;
	}

	static bool RunSmallTypes(VkContext ctx)
	{
		const uint32 N = 65536;
		Out(scope $"  16/8-bit storage test: {N} elements, buffers uint16[] + uint8[] -> uint16[], uint8[], uint32[]");

		VkHandle module;
		if (!ctx.CreateShaderModule(&VkShaders.SmallTypesWords[0], VkShaders.SmallTypesWords.Count, out module)) return Fail(ctx, "shader module");
		uint32[5] types = .(VkConst.DESC_STORAGE_BUFFER, VkConst.DESC_STORAGE_BUFFER, VkConst.DESC_STORAGE_BUFFER, VkConst.DESC_STORAGE_BUFFER, VkConst.DESC_STORAGE_BUFFER);
		VkHandle setLayout;
		if (!ctx.CreateSetLayout(&types[0], 5, out setLayout)) return Fail(ctx, "descriptor set layout");
		VkSpec[1] spec = .(VkSpec(0, 64));
		VkPipe pipe = ctx.CreateComputePipeline(module, &setLayout, 1, 4, &spec[0], 1, "smalltypes");
		if (pipe == null) return Fail(ctx, "compute pipeline");

		// stage = [in16 | in8], readback = [out16 | out8 | out32]
		const uint64 In16Bytes = N * 2;
		const uint64 In8Bytes = N;
		const uint64 Out16Bytes = N * 2;
		const uint64 Out8Bytes = N;
		const uint64 Out32Bytes = N * 4;
		let stage = ctx.CreateBuffer(In16Bytes + In8Bytes, VkConst.BUF_TRANSFER_SRC, .Upload, "stage");
		let in16 = ctx.CreateBuffer(In16Bytes, VkConst.BUF_STORAGE | VkConst.BUF_TRANSFER_DST, .Device, "in16");
		let in8 = ctx.CreateBuffer(In8Bytes, VkConst.BUF_STORAGE | VkConst.BUF_TRANSFER_DST, .Device, "in8");
		let out16 = ctx.CreateBuffer(Out16Bytes, VkConst.BUF_STORAGE | VkConst.BUF_TRANSFER_SRC | VkConst.BUF_TRANSFER_DST, .Device, "out16");
		let out8 = ctx.CreateBuffer(Out8Bytes, VkConst.BUF_STORAGE | VkConst.BUF_TRANSFER_SRC | VkConst.BUF_TRANSFER_DST, .Device, "out8");
		let out32 = ctx.CreateBuffer(Out32Bytes, VkConst.BUF_STORAGE | VkConst.BUF_TRANSFER_SRC | VkConst.BUF_TRANSFER_DST, .Device, "out32");
		let back = ctx.CreateBuffer(Out16Bytes + Out8Bytes + Out32Bytes, VkConst.BUF_TRANSFER_DST, .Readback, "readback");
		if (stage == null || in16 == null || in8 == null || out16 == null || out8 == null || out32 == null || back == null) return Fail(ctx, "buffer creation");

		uint16[] a16 = new uint16[N];
		uint8[] b8 = new uint8[N];
		defer { delete a16; delete b8; }
		for (uint32 i < N)
		{
			a16[i] = (uint16)(i * 40503 + 7);
			b8[i] = (uint8)(i * 31 + 5);
		}
		if (!ctx.Write(stage, a16.CArray(), In16Bytes, 0)) return Fail(ctx, "upload in16");
		if (!ctx.Write(stage, b8.CArray(), In8Bytes, In16Bytes)) return Fail(ctx, "upload in8");

		VkHandle pool;
		if (!ctx.CreateDescriptorPool(1, 5, 0, out pool)) return Fail(ctx, "descriptor pool");
		VkHandle set;
		if (!ctx.AllocateSet(pool, setLayout, out set)) return Fail(ctx, "descriptor set");
		VkBuffer[5] binds = .(in16, in8, out16, out8, out32);
		ctx.WriteStorageBuffers(set, 0, &binds[0], 5);

		if (!ctx.BeginCommands()) return Fail(ctx, "begin commands");
		ctx.CmdCopy(stage, in16, In16Bytes, 0, 0);
		ctx.CmdCopy(stage, in8, In8Bytes, In16Bytes, 0);
		ctx.CmdFill(out16, 0xCDCDCDCD);
		ctx.CmdFill(out8, 0xCDCDCDCD);
		ctx.CmdFill(out32, 0xCDCDCDCD);
		ctx.CmdBarrier(VkConst.PIPE_TRANSFER, VkConst.ACCESS_TRANSFER_WRITE, VkConst.PIPE_COMPUTE_SHADER, VkConst.ACCESS_SHADER_READ | VkConst.ACCESS_SHADER_WRITE);
		ctx.CmdTimestamp(0, VkConst.PIPE_COMPUTE_SHADER);
		ctx.CmdBind(pipe, &set, 1);
		uint32 pc = N;
		ctx.CmdPush(pipe, &pc, 4);
		ctx.CmdDispatch(N / 64);
		ctx.CmdTimestamp(1, VkConst.PIPE_COMPUTE_SHADER);
		ctx.CmdBarrier(VkConst.PIPE_COMPUTE_SHADER, VkConst.ACCESS_SHADER_WRITE, VkConst.PIPE_TRANSFER, VkConst.ACCESS_TRANSFER_READ);
		ctx.CmdCopy(out16, back, Out16Bytes, 0, 0);
		ctx.CmdCopy(out8, back, Out8Bytes, 0, Out16Bytes);
		ctx.CmdCopy(out32, back, Out32Bytes, 0, Out16Bytes + Out8Bytes);
		ctx.CmdBarrier(VkConst.PIPE_TRANSFER, VkConst.ACCESS_TRANSFER_WRITE, VkConst.PIPE_HOST, VkConst.ACCESS_HOST_READ);
		let sw = scope Stopwatch();
		sw.Start();
		if (!ctx.SubmitAndWait()) return Fail(ctx, "submit");
		sw.Stop();

		uint16[] o16 = new uint16[N];
		uint8[] o8 = new uint8[N];
		uint32[] o32 = new uint32[N];
		defer { delete o16; delete o8; delete o32; }
		if (!ctx.Read(back, o16.CArray(), Out16Bytes, 0)) return Fail(ctx, "readback out16");
		if (!ctx.Read(back, o8.CArray(), Out8Bytes, Out16Bytes)) return Fail(ctx, "readback out8");
		if (!ctx.Read(back, o32.CArray(), Out32Bytes, Out16Bytes + Out8Bytes)) return Fail(ctx, "readback out32");
		int bad16 = 0, bad8 = 0, bad32 = 0;
		for (uint32 i < N)
		{
			uint32 a = a16[i], b = b8[i];
			if (o32[i] != a * 1000 + b) { if (bad32 < 3) Out(scope $"    out32[{i}] = {o32[i]}, expected {a * 1000 + b}"); bad32++; }
			if (o16[i] != (uint16)(a + b)) { if (bad16 < 3) Out(scope $"    out16[{i}] = {o16[i]}, expected {(uint16)(a + b)}"); bad16++; }
			if (o8[i] != (uint8)(a ^ b)) { if (bad8 < 3) Out(scope $"    out8[{i}] = {o8[i]}, expected {(uint8)(a ^ b)}"); bad8++; }
		}
		double gpuMs;
		String gpu = scope .();
		if (ctx.GetGpuTimeMs(out gpuMs)) gpu.AppendF("{:F4} ms", gpuMs); else gpu.Append("n/a (no timestamps)");
		if (bad16 + bad8 + bad32 == 0)
		{
			Out(scope $"    PASS  16-bit load/store, 8-bit load/store and 32-bit output verified for all {N} elements; GPU time {gpu}");
			sPasses++;
			return true;
		}
		Out(scope $"    FAIL  wrong elements: out16 {bad16}, out8 {bad8}, out32 {bad32}; GPU time {gpu}");
		sFailures++;
		return false;
	}

	// ---- driver -------------------------------------------------------------------------------------------

	static void PrintUntested(StringView reason)
	{
		Out("Could not test on this machine:");
		Out(scope $"  - everything that needs a GPU: physical device query, vkCreateDevice with the feature chain, memory type selection,");
		Out(scope $"    buffers, shader module / pipeline creation, descriptor sets, dispatch, barriers, fence wait, timestamps, readback");
		Out(scope $"  - the 16/8-bit storage shader and the specialization-constant / push-constant plumbing");
		Out(scope $"  ({reason})");
	}

	public static int Run()
	{
		Out("BeefEmu Vulkan self-check (stage 1: compute wrapper for the N64 RDP acceleration layer)");
		Out("(progress lines '[step] ...' precede every group of driver calls; if the program crashes, the last [step] line says where)");
		VkContext.StepLog = => LogStep;

		// 1. struct layout
		bool layoutOk = LayoutCheck();
		Out(layoutOk ? "[layout] struct size self-check: OK (all hand-declared Vulkan structs match the ABI sizes)"
			: "[layout] struct size self-check: FAILED (see mismatches above) - do not trust the GPU results");
		if (!layoutOk) sFailures++;

		// SPIR-V structural check of the embedded shaders (needs no GPU)
		{
			let e1 = scope String();
			let e2 = scope String();
			bool ok1 = SpirvCheck.Validate(&VkShaders.ScaleWords[0], VkShaders.ScaleWords.Count, e1);
			bool ok2 = SpirvCheck.Validate(&VkShaders.SmallTypesWords[0], VkShaders.SmallTypesWords.Count, e2);
			Out(scope $"[spirv] embedded shader 'scale' ({VkShaders.ScaleWords.Count} words): {(ok1 ? "structure OK" : e1)}");
			Out(scope $"[spirv] embedded shader 'smalltypes' ({VkShaders.SmallTypesWords.Count} words): {(ok2 ? "structure OK" : e2)}");
			if (!ok1 || !ok2) sFailures++;
		}

		// 2. loader + instance + devices
		let ctx = scope VkContext();
		if (!ctx.Init())
		{
			if (!VkApi.IsLoaded)
			{
				Out(scope $"[loader] {ctx.Error}");
				Out("no Vulkan device found (Vulkan loader missing)");
				PrintUntested("loader missing");
			}
			else
			{
				String lv = scope .();
				VkConst.AppendVersion(lv, ctx.LoaderVersion);
				Out(scope $"[loader] vulkan-1.dll loaded, instance version {lv}, {ctx.InstanceLayers.Count} instance layers");
				Out(scope $"[instance] {ctx.Error}");
				if (ctx.NoDeviceFound)
				{
					Out("no Vulkan device found (loader present, no driver)");
					PrintUntested("loader present, no driver / ICD registered or no Vulkan-capable GPU");
				}
				else
				{
					Out("Vulkan initialisation failed (loader and driver present, see the message above)");
					PrintUntested("initialisation failed");
					Out("RESULT: Vulkan init FAILED (exit 1)");
					return 1;
				}
			}
			Out(sFailures == 0 ? "RESULT: no device, nothing to run; internal checks passed (exit 0)" : "RESULT: no device, and an internal check FAILED (exit 1)");
			return sFailures == 0 ? 0 : 1;
		}

		String lv = scope .();
		VkConst.AppendVersion(lv, ctx.LoaderVersion);
		Out(scope $"[loader] vulkan-1.dll loaded, instance version {lv}, {ctx.InstanceLayers.Count} instance layers{(ctx.ValidationEnabled ? ", VK_LAYER_KHRONOS_validation ENABLED" : "")}");
		{
			bool hasVal = false;
			for (let l in ctx.InstanceLayers) if (l == "VK_LAYER_KHRONOS_validation") hasVal = true;
			if (!ctx.ValidationEnabled) Out(scope $"[loader] validation layer installed: {(hasVal ? "yes (set VK_VALIDATE=1 to enable)" : "no")}");
		}

		let why = scope String();
		let pick = ctx.PickDevice(why);
		Out(scope $"[devices] {ctx.Devices.Count} physical device(s):");
		for (let d in ctx.Devices) PrintDevice(d, d === pick);
		if (pick == null)
		{
			Out("no usable Vulkan device found (devices exist but none has Vulkan 1.1 + a compute queue)");
			PrintUntested("no usable device");
			return sFailures == 0 ? 0 : 1;
		}
		Out(scope $"[select] using device [{pick.index}] {pick.name}: {why}");

		// 3. logical device
		if (!ctx.CreateDevice(pick))
		{
			Out(scope $"[device] FAIL: {ctx.Error}");
			return 1;
		}
		String exts = scope .();
		for (let e in ctx.EnabledExtensions) { if (!exts.IsEmpty) exts.Append(", "); exts.Append(e); }
		Out(scope $"[device] created: queue family {ctx.QueueFamily}, extensions enabled: {(exts.IsEmpty ? "(none)" : exts)}");
		Out(scope $"[device] enabled: storageBuffer16BitAccess={ctx.Enabled16} storageBuffer8BitAccess={ctx.Enabled8} shaderInt16={ctx.EnabledInt16} shaderInt8={ctx.EnabledInt8} shaderInt64={ctx.EnabledInt64} subgroupSizeControl={ctx.EnabledSubgroupSizeControl} timelineSemaphore={ctx.EnabledTimeline}");
		Out(scope $"[device] timestamps: {(ctx.HasTimestamps ? scope $"yes, {ctx.TimestampPeriodNs} ns/tick" : "no")}");

		let lim = ref pick.props.limits;
		Out("[test 1] compute smoke test: out[i] = in[i] * 3 + 1");
		RunScale(ctx, VkShaders.DefaultWorkgroup, 65536);
		uint32 wg2 = 128;
		if (ctx.Broken)
			Out("  (second run skipped: the first submission failed)");
		else if (lim.maxComputeWorkGroupSize[0] >= wg2 && lim.maxComputeWorkGroupInvocations >= wg2)
			RunScale(ctx, wg2, 65536 - 37); // other specialization value, count not a multiple of the workgroup, tail must stay untouched
		else
			Out("  (second specialization value skipped: device limits workgroup size below 128)");

		Out("[test 2] 16-bit and 8-bit storage buffer access");
		if (ctx.Broken)
		{
			Out("  SKIPPED: an earlier submission failed, the device is not trusted any more");
			NotTested("16/8-bit storage test");
		}
		else if (ctx.Enabled16 && ctx.Enabled8)
			RunSmallTypes(ctx);
		else
		{
			Out(scope $"  SKIPPED: storageBuffer16BitAccess={ctx.Enabled16}, storageBuffer8BitAccess={ctx.Enabled8} (ParaLLEl-RDP cannot run on this device)");
			NotTested("16/8-bit storage test");
		}

		if (ctx.HasMessenger)
		{
			Out(scope $"[validation] layer messages: {VkContext.ValidationErrors} error(s), {VkContext.ValidationWarnings} warning(s)");
			if (VkContext.ValidationErrors > 0) sFailures++;
		}
		else if (ctx.ValidationEnabled)
			Out("[validation] layer enabled but VK_EXT_debug_utils is unavailable: its messages may not appear on this console");
		Out("");
		Out(scope $"SUMMARY: {sPasses} passed, {sFailures} failed, {sNotTested.Count} skipped");
		if (sFailures == 0) Out("VKTEST PASS");
		else Out("VKTEST FAIL");
		return sFailures == 0 ? 0 : 1;
	}
}
