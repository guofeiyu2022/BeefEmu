// Minimal Vulkan compute wrapper: instance, physical device query/selection, logical device, buffers, shader modules,
// descriptor sets, compute pipelines (push constants + specialization constants), one command buffer, fence wait.
// Every Vulkan call is checked; failures set VkContext.Error to a readable string and return false. Nothing here
// throws or crashes when the loader or a device is missing.
using System;
using System.Collections;
using System.Diagnostics;

namespace BeefEmu.Vk;

enum VkMemKind
{
	Device,   // DEVICE_LOCAL, avoids host-visible (BAR) types when possible: storage buffers the GPU works on
	Upload,   // HOST_VISIBLE | HOST_COHERENT, persistently mapped: CPU writes, GPU reads (staging)
	Readback, // HOST_VISIBLE | HOST_COHERENT (+ HOST_CACHED if available), persistently mapped: GPU writes, CPU reads
}

class VkBuffer
{
	public VkHandle buffer;
	public VkHandle memory;
	public uint64 size;
	public uint64 allocSize;
	public uint32 memTypeIndex;
	public uint32 memFlags;
	public void* mapped; // null for device-only memory
	public bool imported; // memory is the caller's own host allocation (VK_EXT_external_memory_host): never unmapped or freed here
	public VkMemKind kind;
	public String name = new .() ~ delete _;
}

class VkPipe
{
	public VkHandle pipeline;
	public VkHandle layout;
	public uint32 pushSize;
	public String name = new .() ~ delete _;
}

struct VkSpec
{
	public uint32 id;
	public uint32 value;
	public this(uint32 id, uint32 value) { this.id = id; this.value = value; }
}

// Everything the report (and ParaLLEl-RDP's init_caps) cares about, per physical device.
class VkDeviceInfo
{
	public int index;
	public void* handle;
	public VkPhysicalDeviceProperties props;
	public String name = new .() ~ delete _;
	public String driverName = new .() ~ delete _;
	public String driverInfo = new .() ~ delete _;
	public uint32 driverId;
	public List<String> extensions = new .() ~ DeleteContainerAndItems!(_);
	public List<VkQueueFamilyProperties> queueFamilies = new .() ~ delete _;
	public VkPhysicalDeviceMemoryProperties mem;
	public VkPhysicalDeviceFeatures features;

	// queue selection
	public int32 computeFamily = -1;  // compute capable, graphics+compute preferred (the VI passes of ParaLLEl are fragment shaders)
	public bool computeFamilyHasGraphics;

	// features / properties relevant to ParaLLEl-RDP
	public bool storageBuffer16, storageBuffer8, shaderInt16, shaderInt8, shaderInt64, robustBufferAccess;
	public bool timelineSemaphore, subgroupSizeControl, computeFullSubgroups;
	public bool extDriverProperties, extExternalMemoryHost, extSubgroupSizeControl;
	public uint32 subgroupSize, subgroupStages, subgroupOps;
	public uint32 minSubgroupSize, maxSubgroupSize, requiredSubgroupSizeStages;
	public uint64 minImportedHostPointerAlignment;
	public bool queried2; // the Properties2 / Features2 chains were queried (apiVersion >= 1.1)

	public bool Usable => queried2 && computeFamily >= 0 && props.apiVersion >= VkConst.API_VERSION_1_1;
	public bool SubgroupAll => (subgroupOps & (VkConst.SUBGROUP_BASIC | VkConst.SUBGROUP_VOTE | VkConst.SUBGROUP_BALLOT | VkConst.SUBGROUP_ARITHMETIC))
		== (VkConst.SUBGROUP_BASIC | VkConst.SUBGROUP_VOTE | VkConst.SUBGROUP_BALLOT | VkConst.SUBGROUP_ARITHMETIC) && (subgroupStages & VkConst.STAGE_COMPUTE) != 0;
	// the hard minimum ParaLLEl-RDP's Renderer::init_caps() checks (rdp_renderer.cpp)
	public bool MeetsParallelRdpMinimum => Usable && storageBuffer16 && storageBuffer8 && props.limits.maxPushConstantsSize >= 128 && props.limits.maxBoundDescriptorSets >= 4;

	public bool HasExt(StringView e)
	{
		for (let x in extensions) if (x == e) return true;
		return false;
	}

	public int Score
	{
		get
		{
			if (!Usable) return -1;
			int s;
			switch (props.deviceType)
			{
			case VkConst.DEVICE_TYPE_DISCRETE_GPU: s = 1000;
			case VkConst.DEVICE_TYPE_INTEGRATED_GPU: s = 500;
			case VkConst.DEVICE_TYPE_VIRTUAL_GPU: s = 200;
			case VkConst.DEVICE_TYPE_CPU: s = 100;
			default: s = 50;
			}
			if (MeetsParallelRdpMinimum) s += 10;
			return s;
		}
	}

	public void DeviceLocalHeapMB(out uint64 deviceLocalMB, out uint64 hostVisibleDeviceLocalMB)
	{
		deviceLocalMB = 0;
		hostVisibleDeviceLocalMB = 0;
		for (uint32 h < mem.memoryHeapCount)
			if ((mem.memoryHeaps[h].flags & VkConst.HEAP_DEVICE_LOCAL) != 0) deviceLocalMB += mem.memoryHeaps[h].size >> 20;
		for (uint32 t < mem.memoryTypeCount)
		{
			let f = mem.memoryTypes[t].propertyFlags;
			if ((f & VkConst.MEM_DEVICE_LOCAL) != 0 && (f & VkConst.MEM_HOST_VISIBLE) != 0)
			{
				let sz = mem.memoryHeaps[mem.memoryTypes[t].heapIndex].size >> 20;
				if (sz > hostVisibleDeviceLocalMB) hostVisibleDeviceLocalMB = sz;
			}
		}
	}
}

class VkContext
{
	public String Error = new .() ~ delete _;

	// Progress markers (printed before groups of driver calls so a crash inside a driver can be located from the log).
	public static function void(StringView) StepLog;
	// Validation layer messages (VK_VALIDATE=1 with VK_EXT_debug_utils)
	public static int ValidationErrors;
	public static int ValidationWarnings;
	public bool Broken; // a submit/wait failed: the command buffer may still be pending, no further GPU work is attempted
	VkHandle mMessenger;
	public bool HasMessenger => mMessenger != 0;

	static void Step(StringView msg)
	{
		if (StepLog != null) StepLog(msg);
	}

	[CallingConvention(.Stdcall)]
	static uint32 ValidationCallback(uint32 severity, uint32 types, VkDebugUtilsMessengerCallbackDataEXT* data, void* user)
	{
		if ((severity & VkConst.DEBUG_SEVERITY_ERROR) != 0) ValidationErrors++;
		else if ((severity & VkConst.DEBUG_SEVERITY_WARNING) != 0) ValidationWarnings++;
		else return 0;
		String s = scope .();
		s.Append((severity & VkConst.DEBUG_SEVERITY_ERROR) != 0 ? "[validation ERROR] " : "[validation warning] ");
		if (data != null && data.pMessageIdName != null) { CStrToString(s, data.pMessageIdName, 200); s.Append(": "); }
		if (data != null && data.pMessage != null) CStrToString(s, data.pMessage, 1500);
		Console.WriteLine(s);
		return 0; // VK_FALSE: do not abort the call
	}

	void* mInstance;
	bool mValidation;
	public List<String> InstanceLayers = new .() ~ DeleteContainerAndItems!(_);
	public uint32 LoaderVersion;
	public List<VkDeviceInfo> Devices = new .() ~ DeleteContainerAndItems!(_);

	// logical device
	public VkDeviceInfo Info;
	public void* mDevice;
	void* mQueue;
	public uint32 QueueFamily;
	VkHandle mCmdPool;
	// Several command buffer / fence / timestamp slots so batches can be in flight at once; Slot selects the one the
	// Begin/Cmd*/Submit calls use (the single-slot users never touch it).
	public const int MaxSlots = 4;
	public int Slot;
	void*[MaxSlots] mCmds;
	VkHandle[MaxSlots] mFences;
	bool[MaxSlots] mSubmitted;
	void* mCmd => mCmds[Slot];
	VkHandle mFence => mFences[Slot];
	VkHandle mQueryPool;
	uint64 mTsMask;
	public float TimestampPeriodNs;
	public bool HasTimestamps;
	public List<String> EnabledExtensions = new .() ~ DeleteContainerAndItems!(_);
	public bool Enabled16, Enabled8, EnabledInt16, EnabledInt8, EnabledInt64, EnabledSubgroupSizeControl, EnabledTimeline;

	List<VkBuffer> mBuffers = new .() ~ delete _;
	List<VkPipe> mPipes = new .() ~ delete _;
	List<VkHandle> mShaders = new .() ~ delete _;
	List<VkHandle> mSetLayouts = new .() ~ delete _;
	List<VkHandle> mPools = new .() ~ delete _;
	List<VkHandle> mViews = new .() ~ delete _;

	// true when Init failed only because there is nothing to run on (no ICD, or zero physical devices)
	public bool NoDeviceFound;
	public bool HasInstance => mInstance != null;
	public bool HasDevice => mDevice != null;
	public bool ValidationEnabled => mValidation;

	public ~this()
	{
		Destroy();
	}

	bool Fail(StringView what, int32 res = 0)
	{
		Error.Clear();
		Error.Append(what);
		if (res != 0)
		{
			Error.AppendF(": {} ({})", VkConst.ResultName(res), res);
			let hint = VkConst.ResultHint(res);
			if (!hint.IsEmpty) Error.AppendF(" - {}", hint);
		}
		return false;
	}

	static void CStrToString(String dst, char8* p, int maxLen)
	{
		for (int i < maxLen)
		{
			if (p[i] == 0) break;
			dst.Append(p[i]);
		}
	}

	// ---- instance + enumeration ------------------------------------------------------------------------

	// Loads the loader, creates an instance (api 1.1) and enumerates/queries all physical devices.
	// Returns false with Error set when the loader is missing, the instance cannot be created, or there is no device.
	public bool Init(bool allowValidation = true)
	{
		if (mInstance != null) return true;
		let err = scope String();
		if (!VkApi.LoadLoader(err)) return Fail(err);

		LoaderVersion = VkConst.API_VERSION_1_0;
		if (VkApi.EnumerateInstanceVersion != null)
		{
			uint32 v = 0;
			if (VkApi.EnumerateInstanceVersion(&v) == VkConst.SUCCESS) LoaderVersion = v;
		}
		if (LoaderVersion < VkConst.API_VERSION_1_1)
			return Fail("Vulkan loader is older than 1.1 (vkEnumerateInstanceVersion missing); need 1.1");

		// optional validation layer
		var layerNames = scope List<char8*>();
		{
			uint32 n = 0;
			VkApi.EnumerateInstanceLayerProperties(&n, null);
			if (n > 0)
			{
				var lp = scope VkLayerProperties[n];
				if (VkApi.EnumerateInstanceLayerProperties(&n, lp.CArray()) >= 0)
				{
					for (uint32 i < n)
					{
						let s = new String();
						CStrToString(s, &lp[i].layerName[0], 256);
						InstanceLayers.Add(s);
					}
				}
			}
			String ev = scope .();
			if (allowValidation)
			{
				if (Environment.GetEnvironmentVariable("VK_VALIDATE", ev) case .Ok)
				{
					bool found = false;
					for (let l in InstanceLayers) if (l == "VK_LAYER_KHRONOS_validation") found = true;
					if (ev == "1" && found) { layerNames.Add("VK_LAYER_KHRONOS_validation"); mValidation = true; }
				}
			}
		}

		Step("vkCreateInstance (api 1.1)");
		VkApplicationInfo app = default;
		app.sType = VkConst.ST_APPLICATION_INFO;
		app.pApplicationName = "BeefEmu";
		app.applicationVersion = 1;
		app.pEngineName = "BeefEmu";
		app.engineVersion = 1;
		app.apiVersion = VkConst.API_VERSION_1_1;

		VkInstanceCreateInfo ici = default;
		ici.sType = VkConst.ST_INSTANCE_CREATE_INFO;
		ici.pApplicationInfo = &app;
		ici.enabledLayerCount = (uint32)layerNames.Count;
		ici.ppEnabledLayerNames = layerNames.Count > 0 ? layerNames.Ptr : null;

		// VK_EXT_debug_utils (only with validation requested) so that the layer's messages reach our console
		var instExts = scope List<char8*>();
		if (mValidation)
		{
			bool hasDebugUtils = false;
			for (int pass < 2)
			{
				uint32 n = 0;
				char8* layer = pass == 0 ? null : "VK_LAYER_KHRONOS_validation";
				if (VkApi.EnumerateInstanceExtensionProperties(layer, &n, null) < 0 || n == 0) continue;
				var ep = scope VkExtensionProperties[n];
				if (VkApi.EnumerateInstanceExtensionProperties(layer, &n, ep.CArray()) < 0) continue;
				for (uint32 i < n)
				{
					let nm = scope String();
					CStrToString(nm, &ep[i].extensionName[0], 256);
					if (nm == "VK_EXT_debug_utils") hasDebugUtils = true;
				}
			}
			if (hasDebugUtils) instExts.Add("VK_EXT_debug_utils");
		}
		ici.enabledExtensionCount = (uint32)instExts.Count;
		ici.ppEnabledExtensionNames = instExts.Count > 0 ? instExts.Ptr : null;

		void* inst = null;
		int32 res = VkApi.CreateInstance(&ici, null, &inst);
		if (res != VkConst.SUCCESS)
		{
			if (res == VkConst.ERROR_INCOMPATIBLE_DRIVER) NoDeviceFound = true;
			return Fail("vkCreateInstance", res);
		}
		if (!VkApi.LoadInstance(inst, err))
		{
			mInstance = inst;
			let msg = scope String(err);
			Destroy();
			return Fail(msg);
		}
		mInstance = inst;

		if (instExts.Count > 0 && VkApi.CreateDebugUtilsMessenger != null)
		{
			VkDebugUtilsMessengerCreateInfoEXT mci = default;
			mci.sType = VkConst.ST_DEBUG_UTILS_MESSENGER_CREATE_INFO;
			mci.messageSeverity = VkConst.DEBUG_SEVERITY_WARNING | VkConst.DEBUG_SEVERITY_ERROR;
			mci.messageType = VkConst.DEBUG_TYPE_GENERAL | VkConst.DEBUG_TYPE_VALIDATION | VkConst.DEBUG_TYPE_PERFORMANCE;
			VkFn.DebugUtilsMessengerCallback cb = => ValidationCallback;
			mci.pfnUserCallback = (void*)cb;
			VkHandle msgr = 0;
			if (VkApi.CreateDebugUtilsMessenger(mInstance, &mci, null, &msgr) == VkConst.SUCCESS) mMessenger = msgr;
		}

		Step("vkEnumeratePhysicalDevices");
		uint32 count = 0;
		res = VkApi.EnumeratePhysicalDevices(mInstance, &count, null);
		if (res < 0) return Fail("vkEnumeratePhysicalDevices", res);
		if (count == 0) NoDeviceFound = true;
		if (count == 0) return Fail("no physical device reported by the Vulkan loader (no driver / ICD installed or no GPU supports Vulkan)");
		var pds = scope void*[count];
		res = VkApi.EnumeratePhysicalDevices(mInstance, &count, pds.CArray());
		if (res < 0) return Fail("vkEnumeratePhysicalDevices", res);
		for (uint32 i < count)
		{
			let di = new VkDeviceInfo();
			di.index = i;
			di.handle = pds[i];
			QueryDevice(di);
			Devices.Add(di);
		}
		return true;
	}

	void QueryDevice(VkDeviceInfo di)
	{
		let pd = di.handle;
		Step(scope $"query physical device {di.index}: properties, extensions, queues, memory");
		VkApi.GetPhysicalDeviceProperties(pd, &di.props);
		CStrToString(di.name, &di.props.deviceName[0], 256);
		VkApi.GetPhysicalDeviceMemoryProperties(pd, &di.mem);

		// device extensions
		{
			uint32 n = 0;
			if (VkApi.EnumerateDeviceExtensionProperties(pd, null, &n, null) >= 0 && n > 0)
			{
				var ep = scope VkExtensionProperties[n];
				if (VkApi.EnumerateDeviceExtensionProperties(pd, null, &n, ep.CArray()) >= 0)
				{
					for (uint32 i < n)
					{
						let s = new String();
						CStrToString(s, &ep[i].extensionName[0], 256);
						di.extensions.Add(s);
					}
				}
			}
		}

		// queue families
		{
			uint32 n = 0;
			VkApi.GetPhysicalDeviceQueueFamilyProperties(pd, &n, null);
			if (n > 0)
			{
				var qp = scope VkQueueFamilyProperties[n];
				VkApi.GetPhysicalDeviceQueueFamilyProperties(pd, &n, qp.CArray());
				for (uint32 i < n) di.queueFamilies.Add(qp[i]);
			}
			int32 best = -1;
			for (int32 i < (int32)di.queueFamilies.Count)
			{
				let f = di.queueFamilies[i].queueFlags;
				if ((f & VkConst.QUEUE_COMPUTE) == 0 || di.queueFamilies[i].queueCount == 0) continue;
				if ((f & VkConst.QUEUE_GRAPHICS) != 0) { best = i; di.computeFamilyHasGraphics = true; break; }
				if (best < 0) best = i;
			}
			di.computeFamily = best;
		}

		if (di.props.apiVersion < VkConst.API_VERSION_1_1) return;

		Step(scope $"query physical device {di.index}: vkGetPhysicalDeviceProperties2 / Features2 chains");
		// Properties2 chain. Only structs whose extension is listed (or that are core 1.1) are chained.
		di.extDriverProperties = di.HasExt("VK_KHR_driver_properties");
		di.extSubgroupSizeControl = di.HasExt("VK_EXT_subgroup_size_control");
		di.extExternalMemoryHost = di.HasExt("VK_EXT_external_memory_host");

		VkPhysicalDeviceSubgroupProperties sg = default;
		sg.sType = VkConst.ST_PHYSICAL_DEVICE_SUBGROUP_PROPERTIES;
		VkPhysicalDeviceDriverProperties drv = default;
		drv.sType = VkConst.ST_PHYSICAL_DEVICE_DRIVER_PROPERTIES;
		VkPhysicalDeviceSubgroupSizeControlProperties sgc = default;
		sgc.sType = VkConst.ST_PHYSICAL_DEVICE_SUBGROUP_SIZE_CONTROL_PROPERTIES;
		VkPhysicalDeviceExternalMemoryHostProperties emh = default;
		emh.sType = VkConst.ST_PHYSICAL_DEVICE_EXTERNAL_MEMORY_HOST_PROPERTIES;

		VkPhysicalDeviceProperties2 p2 = default;
		p2.sType = VkConst.ST_PHYSICAL_DEVICE_PROPERTIES_2;
		void** tail = &p2.pNext;
		*tail = &sg; tail = &sg.pNext;
		if (di.extDriverProperties) { *tail = &drv; tail = &drv.pNext; }
		if (di.extSubgroupSizeControl) { *tail = &sgc; tail = &sgc.pNext; }
		if (di.extExternalMemoryHost) { *tail = &emh; tail = &emh.pNext; }
		VkApi.GetPhysicalDeviceProperties2(pd, &p2);

		di.subgroupSize = sg.subgroupSize;
		di.subgroupStages = sg.supportedStages;
		di.subgroupOps = sg.supportedOperations;
		if (di.extDriverProperties)
		{
			di.driverId = drv.driverID;
			CStrToString(di.driverName, &drv.driverName[0], 256);
			CStrToString(di.driverInfo, &drv.driverInfo[0], 256);
		}
		if (di.extSubgroupSizeControl)
		{
			di.minSubgroupSize = sgc.minSubgroupSize;
			di.maxSubgroupSize = sgc.maxSubgroupSize;
			di.requiredSubgroupSizeStages = sgc.requiredSubgroupSizeStages;
		}
		if (di.extExternalMemoryHost) di.minImportedHostPointerAlignment = emh.minImportedHostPointerAlignment;

		// Features2 chain
		VkPhysicalDevice16BitStorageFeatures f16 = default;
		f16.sType = VkConst.ST_PHYSICAL_DEVICE_16BIT_STORAGE_FEATURES;
		VkPhysicalDevice8BitStorageFeatures f8 = default;
		f8.sType = VkConst.ST_PHYSICAL_DEVICE_8BIT_STORAGE_FEATURES;
		VkPhysicalDeviceShaderFloat16Int8Features fi8 = default;
		fi8.sType = VkConst.ST_PHYSICAL_DEVICE_SHADER_FLOAT16_INT8_FEATURES;
		VkPhysicalDeviceTimelineSemaphoreFeatures tl = default;
		tl.sType = VkConst.ST_PHYSICAL_DEVICE_TIMELINE_SEMAPHORE_FEATURES;
		VkPhysicalDeviceSubgroupSizeControlFeatures sgf = default;
		sgf.sType = VkConst.ST_PHYSICAL_DEVICE_SUBGROUP_SIZE_CONTROL_FEATURES;

		bool has8 = di.HasExt("VK_KHR_8bit_storage");
		bool hasFi8 = di.HasExt("VK_KHR_shader_float16_int8");
		bool hasTl = di.HasExt("VK_KHR_timeline_semaphore");

		VkPhysicalDeviceFeatures2 f2 = default;
		f2.sType = VkConst.ST_PHYSICAL_DEVICE_FEATURES_2;
		tail = &f2.pNext;
		*tail = &f16; tail = &f16.pNext;
		if (has8) { *tail = &f8; tail = &f8.pNext; }
		if (hasFi8) { *tail = &fi8; tail = &fi8.pNext; }
		if (hasTl) { *tail = &tl; tail = &tl.pNext; }
		if (di.extSubgroupSizeControl) { *tail = &sgf; tail = &sgf.pNext; }
		VkApi.GetPhysicalDeviceFeatures2(pd, &f2);

		di.features = f2.features;
		di.storageBuffer16 = f16.storageBuffer16BitAccess != 0;
		di.storageBuffer8 = has8 && f8.storageBuffer8BitAccess != 0;
		di.shaderInt8 = hasFi8 && fi8.shaderInt8 != 0;
		di.shaderInt16 = f2.features.f[VkConst.FEAT_SHADER_INT16] != 0;
		di.shaderInt64 = f2.features.f[VkConst.FEAT_SHADER_INT64] != 0;
		di.robustBufferAccess = f2.features.f[0] != 0; // robustBufferAccess: out of range buffer reads return 0 instead of hanging the GPU
		di.timelineSemaphore = hasTl && tl.timelineSemaphore != 0;
		di.subgroupSizeControl = di.extSubgroupSizeControl && sgf.subgroupSizeControl != 0;
		di.computeFullSubgroups = di.extSubgroupSizeControl && sgf.computeFullSubgroups != 0;
		di.queried2 = true;
	}

	// Picks the device to use: VK_DEVICE=<index> if set, else the best score (discrete > integrated > virtual > cpu).
	public VkDeviceInfo PickDevice(String why)
	{
		String ev = scope .();
		if (Environment.GetEnvironmentVariable("VK_DEVICE", ev) case .Ok)
		if (!ev.IsEmpty)
		{
			if (int32.Parse(ev) case .Ok(let idx))
			{
				if (idx >= 0 && idx < Devices.Count)
				{
					why.AppendF("VK_DEVICE={} override", idx);
					if (!Devices[idx].Usable) why.Append(" (warning: device lacks a compute queue or Vulkan 1.1)");
					return Devices[idx];
				}
				why.AppendF("VK_DEVICE={} is out of range (0..{}), using automatic choice; ", idx, Devices.Count - 1);
			}
			else why.AppendF("VK_DEVICE='{}' is not a number, using automatic choice; ", ev);
		}
		VkDeviceInfo best = null;
		for (let d in Devices)
			if (d.Score >= 0 && (best == null || d.Score > best.Score)) best = d;
		if (best != null) why.AppendF("best score ({})", VkConst.DeviceTypeName(best.props.deviceType));
		return best;
	}

	// ---- logical device --------------------------------------------------------------------------------

	public bool CreateDevice(VkDeviceInfo di)
	{
		if (mDevice != null) return Fail("device already created");
		if (mInstance == null) return Fail("no Vulkan instance");
		if (!di.Usable) return Fail("selected device has no compute queue or does not support Vulkan 1.1");
		Info = di;
		QueueFamily = (uint32)di.computeFamily;

		// extensions: enable the ones ParaLLEl-RDP can use when the device offers them
		StringView[7] wanted = .("VK_KHR_8bit_storage", "VK_KHR_shader_float16_int8", "VK_KHR_driver_properties", "VK_EXT_subgroup_size_control",
			"VK_KHR_timeline_semaphore", "VK_EXT_external_memory_host", "VK_KHR_portability_subset");
		for (let w in wanted)
			if (di.HasExt(w)) EnabledExtensions.Add(new String(w));
		var extPtrs = scope List<char8*>();
		for (let e in EnabledExtensions) extPtrs.Add(e.CStr());

		// feature chain: enable exactly what was reported as supported
		VkPhysicalDevice16BitStorageFeatures f16 = default;
		f16.sType = VkConst.ST_PHYSICAL_DEVICE_16BIT_STORAGE_FEATURES;
		f16.storageBuffer16BitAccess = di.storageBuffer16 ? 1 : 0;
		VkPhysicalDevice8BitStorageFeatures f8 = default;
		f8.sType = VkConst.ST_PHYSICAL_DEVICE_8BIT_STORAGE_FEATURES;
		f8.storageBuffer8BitAccess = di.storageBuffer8 ? 1 : 0;
		VkPhysicalDeviceShaderFloat16Int8Features fi8 = default;
		fi8.sType = VkConst.ST_PHYSICAL_DEVICE_SHADER_FLOAT16_INT8_FEATURES;
		fi8.shaderInt8 = di.shaderInt8 ? 1 : 0;
		VkPhysicalDeviceTimelineSemaphoreFeatures tl = default;
		tl.sType = VkConst.ST_PHYSICAL_DEVICE_TIMELINE_SEMAPHORE_FEATURES;
		tl.timelineSemaphore = di.timelineSemaphore ? 1 : 0;
		VkPhysicalDeviceSubgroupSizeControlFeatures sgf = default;
		sgf.sType = VkConst.ST_PHYSICAL_DEVICE_SUBGROUP_SIZE_CONTROL_FEATURES;
		sgf.subgroupSizeControl = di.subgroupSizeControl ? 1 : 0;
		sgf.computeFullSubgroups = di.computeFullSubgroups ? 1 : 0;

		VkPhysicalDeviceFeatures2 f2 = default;
		f2.sType = VkConst.ST_PHYSICAL_DEVICE_FEATURES_2;
		void** tail = &f2.pNext;
		*tail = &f16; tail = &f16.pNext;
		if (di.HasExt("VK_KHR_8bit_storage")) { *tail = &f8; tail = &f8.pNext; }
		if (di.HasExt("VK_KHR_shader_float16_int8")) { *tail = &fi8; tail = &fi8.pNext; }
		if (di.HasExt("VK_KHR_timeline_semaphore")) { *tail = &tl; tail = &tl.pNext; }
		if (di.extSubgroupSizeControl) { *tail = &sgf; tail = &sgf.pNext; }
		f2.features.f[VkConst.FEAT_SHADER_INT16] = di.shaderInt16 ? 1 : 0;
		f2.features.f[VkConst.FEAT_SHADER_INT64] = di.shaderInt64 ? 1 : 0;
		f2.features.f[0] = di.robustBufferAccess ? 1 : 0; // robustBufferAccess (ParaLLEl relies on it for garbage TMEM load addresses)

		float prio = 1.0f;
		VkDeviceQueueCreateInfo qci = default;
		qci.sType = VkConst.ST_DEVICE_QUEUE_CREATE_INFO;
		qci.queueFamilyIndex = QueueFamily;
		qci.queueCount = 1;
		qci.pQueuePriorities = &prio;

		VkDeviceCreateInfo dci = default;
		dci.sType = VkConst.ST_DEVICE_CREATE_INFO;
		dci.pNext = &f2; // pEnabledFeatures must stay null when a VkPhysicalDeviceFeatures2 is chained
		dci.queueCreateInfoCount = 1;
		dci.pQueueCreateInfos = &qci;
		dci.enabledExtensionCount = (uint32)extPtrs.Count;
		dci.ppEnabledExtensionNames = extPtrs.Count > 0 ? extPtrs.Ptr : null;

		Step(scope $"vkCreateDevice on [{di.index}] {di.name}");
		void* dev = null;
		int32 res = VkApi.CreateDevice(di.handle, &dci, null, &dev);
		if (res != VkConst.SUCCESS) return Fail("vkCreateDevice", res);

		let err = scope String();
		if (!VkApi.LoadDevice(dev, err))
		{
			mDevice = dev;
			let msg = scope String(err);
			DestroyDeviceObjects();
			return Fail(msg);
		}
		mDevice = dev;
		Enabled16 = di.storageBuffer16;
		Enabled8 = di.storageBuffer8;
		EnabledInt16 = di.shaderInt16;
		EnabledInt8 = di.shaderInt8;
		EnabledInt64 = di.shaderInt64;
		EnabledSubgroupSizeControl = di.subgroupSizeControl;
		EnabledTimeline = di.timelineSemaphore;

		VkApi.GetDeviceQueue(mDevice, QueueFamily, 0, &mQueue);
		if (mQueue == null) return Fail("vkGetDeviceQueue returned a null queue");

		VkCommandPoolCreateInfo cpi = default;
		cpi.sType = VkConst.ST_COMMAND_POOL_CREATE_INFO;
		cpi.flags = VkConst.COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER;
		cpi.queueFamilyIndex = QueueFamily;
		res = VkApi.CreateCommandPool(mDevice, &cpi, null, &mCmdPool);
		if (res != VkConst.SUCCESS) return Fail("vkCreateCommandPool", res);

		VkCommandBufferAllocateInfo cai = default;
		cai.sType = VkConst.ST_COMMAND_BUFFER_ALLOCATE_INFO;
		cai.commandPool = mCmdPool;
		cai.level = VkConst.COMMAND_BUFFER_LEVEL_PRIMARY;
		cai.commandBufferCount = MaxSlots;
		res = VkApi.AllocateCommandBuffers(mDevice, &cai, &mCmds[0]);
		if (res != VkConst.SUCCESS) return Fail("vkAllocateCommandBuffers", res);

		VkFenceCreateInfo fci = default;
		fci.sType = VkConst.ST_FENCE_CREATE_INFO;
		for (int i < MaxSlots)
		{
			res = VkApi.CreateFence(mDevice, &fci, null, &mFences[i]);
			if (res != VkConst.SUCCESS) return Fail("vkCreateFence", res);
		}

		// timestamps (optional)
		let validBits = di.queueFamilies[(int)QueueFamily].timestampValidBits;
		if (validBits > 0 && di.props.limits.timestampPeriod > 0)
		{
			VkQueryPoolCreateInfo qpi = default;
			qpi.sType = VkConst.ST_QUERY_POOL_CREATE_INFO;
			qpi.queryType = VkConst.QUERY_TYPE_TIMESTAMP;
			qpi.queryCount = 2 * MaxSlots;
			res = VkApi.CreateQueryPool(mDevice, &qpi, null, &mQueryPool);
			if (res == VkConst.SUCCESS)
			{
				HasTimestamps = true;
				TimestampPeriodNs = di.props.limits.timestampPeriod;
				mTsMask = validBits >= 64 ? ~0UL : ((1UL << validBits) - 1);
			}
		}
		return true;
	}

	// ---- memory / buffers ------------------------------------------------------------------------------

	int32 FindMemoryType(uint32 typeBits, uint32 required, uint32 preferred, uint32 avoid)
	{
		VkPhysicalDeviceMemoryProperties* mp = &Info.mem;
		// pass 0: required+preferred, none of avoid; pass 1: required, none of avoid; pass 2: required only
		for (int pass < 3)
		{
			for (uint32 i < mp.memoryTypeCount)
			{
				if ((typeBits & (1U << i)) == 0) continue;
				let f = mp.memoryTypes[i].propertyFlags;
				if ((f & required) != required) continue;
				if (pass == 0 && ((f & preferred) != preferred || (f & avoid) != 0)) continue;
				if (pass == 1 && (f & avoid) != 0) continue;
				return (int32)i;
			}
		}
		return -1;
	}

	public VkBuffer CreateBuffer(uint64 size, uint32 usage, VkMemKind kind, StringView name = "")
	{
		if (mDevice == null) { Fail("no device"); return null; }
		if (size == 0) { Fail("zero-sized buffer"); return null; }
		VkBufferCreateInfo bci = default;
		bci.sType = VkConst.ST_BUFFER_CREATE_INFO;
		bci.size = size;
		bci.usage = usage;
		bci.sharingMode = VkConst.SHARING_MODE_EXCLUSIVE;
		VkHandle buf = 0;
		int32 res = VkApi.CreateBuffer(mDevice, &bci, null, &buf);
		if (res != VkConst.SUCCESS) { Fail("vkCreateBuffer", res); return null; }

		VkMemoryRequirements req = default;
		VkApi.GetBufferMemoryRequirements(mDevice, buf, &req);

		int32 type;
		switch (kind)
		{
		case .Device: type = FindMemoryType(req.memoryTypeBits, VkConst.MEM_DEVICE_LOCAL, 0, VkConst.MEM_HOST_VISIBLE);
		case .Upload: type = FindMemoryType(req.memoryTypeBits, VkConst.MEM_HOST_VISIBLE | VkConst.MEM_HOST_COHERENT, 0, VkConst.MEM_DEVICE_LOCAL);
		case .Readback:
			// CPU reads must come from cached memory (uncached reads run at a few hundred MB/s); on integrated GPUs every
			// type is device local, so the old "avoid device local" preference never found the cached one.
			type = FindMemoryType(req.memoryTypeBits, VkConst.MEM_HOST_VISIBLE | VkConst.MEM_HOST_COHERENT | VkConst.MEM_HOST_CACHED, 0, 0);
			if (type < 0) type = FindMemoryType(req.memoryTypeBits, VkConst.MEM_HOST_VISIBLE | VkConst.MEM_HOST_COHERENT, VkConst.MEM_HOST_CACHED, VkConst.MEM_DEVICE_LOCAL);
		default: type = -1;
		}
		if (type < 0)
		{
			VkApi.DestroyBuffer(mDevice, buf, null);
			Fail(scope $"no suitable memory type for buffer '{name}' ({kind})");
			return null;
		}

		VkMemoryAllocateInfo mai = default;
		mai.sType = VkConst.ST_MEMORY_ALLOCATE_INFO;
		mai.allocationSize = req.size;
		mai.memoryTypeIndex = (uint32)type;
		VkHandle mem = 0;
		res = VkApi.AllocateMemory(mDevice, &mai, null, &mem);
		if (res != VkConst.SUCCESS)
		{
			VkApi.DestroyBuffer(mDevice, buf, null);
			Fail(scope $"vkAllocateMemory({req.size} bytes) for '{name}'", res);
			return null;
		}
		res = VkApi.BindBufferMemory(mDevice, buf, mem, 0);
		if (res != VkConst.SUCCESS)
		{
			VkApi.FreeMemory(mDevice, mem, null);
			VkApi.DestroyBuffer(mDevice, buf, null);
			Fail("vkBindBufferMemory", res);
			return null;
		}

		let b = new VkBuffer();
		b.buffer = buf;
		b.memory = mem;
		b.size = size;
		b.allocSize = req.size;
		b.memTypeIndex = (uint32)type;
		b.memFlags = Info.mem.memoryTypes[type].propertyFlags;
		b.kind = kind;
		b.name.Set(name);
		if (kind != .Device)
		{
			void* p = null;
			res = VkApi.MapMemory(mDevice, mem, 0, VkConst.WHOLE_SIZE, 0, &p);
			if (res != VkConst.SUCCESS)
			{
				VkApi.FreeMemory(mDevice, mem, null);
				VkApi.DestroyBuffer(mDevice, buf, null);
				delete b;
				Fail("vkMapMemory", res);
				return null;
			}
			b.mapped = p;
		}
		mBuffers.Add(b);
		return b;
	}

	// True when host allocations can be handed to the GPU as buffers.
	public bool CanImportHost => HasDevice && VkApi.GetMemoryHostPointerProperties != null && Info != null && Info.HasExt("VK_EXT_external_memory_host") && Info.minImportedHostPointerAlignment != 0;

	// Wraps an existing host allocation (aligned to minImportedHostPointerAlignment, size a multiple of it) as a storage buffer:
	// the GPU then reads and writes that very memory (zero copy). Needs coherent host memory (no flush / invalidate calls are made).
	public VkBuffer CreateImportedBuffer(void* ptr, uint64 size, uint32 usage, StringView name = "")
	{
		if (!CanImportHost) { Fail("VK_EXT_external_memory_host is not available"); return null; }
		let align = Info.minImportedHostPointerAlignment;
		if (((uint64)(int)ptr % align) != 0 || size % align != 0) { Fail(scope $"host allocation for '{name}' is not aligned to {align}"); return null; }

		VkMemoryHostPointerProperties hp = default;
		hp.sType = VkConst.ST_MEMORY_HOST_POINTER_PROPERTIES;
		int32 res = VkApi.GetMemoryHostPointerProperties(mDevice, VkConst.HANDLE_TYPE_HOST_ALLOCATION, ptr, &hp);
		if (res != VkConst.SUCCESS) { Fail("vkGetMemoryHostPointerPropertiesEXT", res); return null; }

		VkExternalMemoryBufferCreateInfo ext = default;
		ext.sType = VkConst.ST_EXTERNAL_MEMORY_BUFFER_CREATE_INFO;
		ext.handleTypes = VkConst.HANDLE_TYPE_HOST_ALLOCATION;
		VkBufferCreateInfo bci = default;
		bci.sType = VkConst.ST_BUFFER_CREATE_INFO;
		bci.pNext = &ext;
		bci.size = size;
		bci.usage = usage;
		bci.sharingMode = VkConst.SHARING_MODE_EXCLUSIVE;
		VkHandle buf = 0;
		res = VkApi.CreateBuffer(mDevice, &bci, null, &buf);
		if (res != VkConst.SUCCESS) { Fail("vkCreateBuffer (imported)", res); return null; }

		VkMemoryRequirements req = default;
		VkApi.GetBufferMemoryRequirements(mDevice, buf, &req);
		let bits = req.memoryTypeBits & hp.memoryTypeBits;
		int32 type = FindMemoryType(bits, VkConst.MEM_HOST_VISIBLE | VkConst.MEM_HOST_COHERENT, VkConst.MEM_HOST_CACHED, 0);
		if (type < 0 || req.size > size)
		{
			VkApi.DestroyBuffer(mDevice, buf, null);
			Fail(scope $"no coherent host memory type can import '{name}'");
			return null;
		}

		VkImportMemoryHostPointerInfo imp = default;
		imp.sType = VkConst.ST_IMPORT_MEMORY_HOST_POINTER_INFO;
		imp.handleType = VkConst.HANDLE_TYPE_HOST_ALLOCATION;
		imp.pHostPointer = ptr;
		VkMemoryAllocateInfo mai = default;
		mai.sType = VkConst.ST_MEMORY_ALLOCATE_INFO;
		mai.pNext = &imp;
		mai.allocationSize = size;
		mai.memoryTypeIndex = (uint32)type;
		VkHandle mem = 0;
		res = VkApi.AllocateMemory(mDevice, &mai, null, &mem);
		if (res != VkConst.SUCCESS)
		{
			VkApi.DestroyBuffer(mDevice, buf, null);
			Fail(scope $"vkAllocateMemory (import of '{name}')", res);
			return null;
		}
		res = VkApi.BindBufferMemory(mDevice, buf, mem, 0);
		if (res != VkConst.SUCCESS)
		{
			VkApi.FreeMemory(mDevice, mem, null);
			VkApi.DestroyBuffer(mDevice, buf, null);
			Fail("vkBindBufferMemory (imported)", res);
			return null;
		}

		let b = new VkBuffer();
		b.buffer = buf;
		b.memory = mem;
		b.size = size;
		b.allocSize = size;
		b.memTypeIndex = (uint32)type;
		b.memFlags = Info.mem.memoryTypes[type].propertyFlags;
		b.kind = .Readback;
		b.name.Set(name);
		b.mapped = ptr;
		b.imported = true;
		mBuffers.Add(b);
		return b;
	}

	public void DestroyBuffer(VkBuffer b)
	{
		if (b == null) return;
		mBuffers.Remove(b);
		if (mDevice != null)
		{
			if (b.mapped != null && !b.imported) VkApi.UnmapMemory(mDevice, b.memory);
			VkApi.DestroyBuffer(mDevice, b.buffer, null);
			VkApi.FreeMemory(mDevice, b.memory, null);
		}
		delete b;
	}

	// CPU -> GPU-visible memory (Upload / Readback buffers are coherent, so no flush is needed).
	public bool Write(VkBuffer b, void* src, uint64 bytes, uint64 offset = 0)
	{
		if (b.mapped == null) return Fail(scope $"buffer '{b.name}' is not host visible");
		if (offset + bytes > b.size) return Fail(scope $"write past the end of buffer '{b.name}'");
		Internal.MemCpy((uint8*)b.mapped + offset, src, (int)bytes);
		return true;
	}

	public bool Read(VkBuffer b, void* dst, uint64 bytes, uint64 offset = 0)
	{
		if (b.mapped == null) return Fail(scope $"buffer '{b.name}' is not host visible");
		if (offset + bytes > b.size) return Fail(scope $"read past the end of buffer '{b.name}'");
		Internal.MemCpy(dst, (uint8*)b.mapped + offset, (int)bytes);
		return true;
	}

	// ---- shaders / pipelines ---------------------------------------------------------------------------

	public bool CreateShaderModule(uint32* words, int wordCount, out VkHandle module)
	{
		module = 0;
		if (mDevice == null) return Fail("no device");
		let err = scope String();
		if (!SpirvCheck.Validate(words, wordCount, err)) return Fail(scope $"SPIR-V structural check: {err}");
		VkShaderModuleCreateInfo ci = default;
		ci.sType = VkConst.ST_SHADER_MODULE_CREATE_INFO;
		ci.codeSize = (uint)wordCount * 4;
		ci.pCode = words;
		int32 res = VkApi.CreateShaderModule(mDevice, &ci, null, &module);
		if (res != VkConst.SUCCESS) { module = 0; return Fail("vkCreateShaderModule", res); }
		mShaders.Add(module);
		return true;
	}

	// One binding per entry, descriptorCount 1, compute stage. types[i] is a VkConst.DESC_* value.
	public bool CreateSetLayout(uint32* types, int count, out VkHandle layout)
	{
		layout = 0;
		if (mDevice == null) return Fail("no device");
		var binds = scope VkDescriptorSetLayoutBinding[count > 0 ? count : 1];
		for (int i < count)
		{
			binds[i] = default;
			binds[i].binding = (uint32)i;
			binds[i].descriptorType = types[i];
			binds[i].descriptorCount = 1;
			binds[i].stageFlags = VkConst.STAGE_COMPUTE;
		}
		VkDescriptorSetLayoutCreateInfo ci = default;
		ci.sType = VkConst.ST_DESCRIPTOR_SET_LAYOUT_CREATE_INFO;
		ci.bindingCount = (uint32)count;
		ci.pBindings = count > 0 ? binds.CArray() : null;
		int32 res = VkApi.CreateDescriptorSetLayout(mDevice, &ci, null, &layout);
		if (res != VkConst.SUCCESS) { layout = 0; return Fail("vkCreateDescriptorSetLayout", res); }
		mSetLayouts.Add(layout);
		return true;
	}

	// Pipeline layout (set layouts + one push constant range for the compute stage) and the compute pipeline with
	// its specialization constants (all 32-bit scalars: int / uint / bool as VkBool32).
	public VkPipe CreateComputePipeline(VkHandle shaderModule, VkHandle* setLayouts, int setCount, uint32 pushBytes, VkSpec* specs, int specCount, StringView name = "")
	{
		if (mDevice == null) { Fail("no device"); return null; }
		Step(scope $"create compute pipeline '{name}'");
		VkPushConstantRange pcr = default;
		pcr.stageFlags = VkConst.STAGE_COMPUTE;
		pcr.offset = 0;
		pcr.size = pushBytes;

		VkPipelineLayoutCreateInfo lci = default;
		lci.sType = VkConst.ST_PIPELINE_LAYOUT_CREATE_INFO;
		lci.setLayoutCount = (uint32)setCount;
		lci.pSetLayouts = setCount > 0 ? setLayouts : null;
		lci.pushConstantRangeCount = pushBytes > 0 ? 1 : 0;
		lci.pPushConstantRanges = pushBytes > 0 ? &pcr : null;
		VkHandle layout = 0;
		int32 res = VkApi.CreatePipelineLayout(mDevice, &lci, null, &layout);
		if (res != VkConst.SUCCESS) { Fail("vkCreatePipelineLayout", res); return null; }

		var entries = scope VkSpecializationMapEntry[specCount > 0 ? specCount : 1];
		var data = scope uint32[specCount > 0 ? specCount : 1];
		for (int i < specCount)
		{
			entries[i] = default;
			entries[i].constantID = specs[i].id;
			entries[i].offset = (uint32)(i * 4);
			entries[i].size = 4;
			data[i] = specs[i].value;
		}
		VkSpecializationInfo si = default;
		si.mapEntryCount = (uint32)specCount;
		si.pMapEntries = entries.CArray();
		si.dataSize = (uint)(specCount * 4);
		si.pData = data.CArray();

		VkComputePipelineCreateInfo pci = default;
		pci.sType = VkConst.ST_COMPUTE_PIPELINE_CREATE_INFO;
		pci.stage.sType = VkConst.ST_PIPELINE_SHADER_STAGE_CREATE_INFO;
		pci.stage.stage = VkConst.STAGE_COMPUTE;
		pci.stage.module = shaderModule;
		pci.stage.pName = "main";
		pci.stage.pSpecializationInfo = specCount > 0 ? &si : null;
		pci.layout = layout;
		pci.basePipelineHandle = 0;
		pci.basePipelineIndex = -1;
		VkHandle pipeline = 0;
		res = VkApi.CreateComputePipelines(mDevice, 0, 1, &pci, null, &pipeline);
		if (res != VkConst.SUCCESS)
		{
			VkApi.DestroyPipelineLayout(mDevice, layout, null);
			Fail(scope $"vkCreateComputePipelines('{name}')", res);
			return null;
		}
		let p = new VkPipe();
		p.pipeline = pipeline;
		p.layout = layout;
		p.pushSize = pushBytes;
		p.name.Set(name);
		mPipes.Add(p);
		return p;
	}

	// ---- descriptor sets -------------------------------------------------------------------------------

	public bool CreateDescriptorPool(uint32 maxSets, uint32 storageBuffers, uint32 uniformBuffers, out VkHandle pool)
	{
		pool = 0;
		if (mDevice == null) return Fail("no device");
		VkDescriptorPoolSize[2] sizes = default;
		uint32 n = 0;
		if (storageBuffers > 0) { sizes[n].type = VkConst.DESC_STORAGE_BUFFER; sizes[n].descriptorCount = storageBuffers; n++; }
		if (uniformBuffers > 0) { sizes[n].type = VkConst.DESC_UNIFORM_BUFFER; sizes[n].descriptorCount = uniformBuffers; n++; }
		VkDescriptorPoolCreateInfo ci = default;
		ci.sType = VkConst.ST_DESCRIPTOR_POOL_CREATE_INFO;
		ci.maxSets = maxSets;
		ci.poolSizeCount = n;
		ci.pPoolSizes = &sizes[0];
		int32 res = VkApi.CreateDescriptorPool(mDevice, &ci, null, &pool);
		if (res != VkConst.SUCCESS) { pool = 0; return Fail("vkCreateDescriptorPool", res); }
		mPools.Add(pool);
		return true;
	}

	public bool AllocateSet(VkHandle pool, VkHandle layout, out VkHandle set)
	{
		set = 0;
		VkHandle l = layout;
		VkDescriptorSetAllocateInfo ai = default;
		ai.sType = VkConst.ST_DESCRIPTOR_SET_ALLOCATE_INFO;
		ai.descriptorPool = pool;
		ai.descriptorSetCount = 1;
		ai.pSetLayouts = &l;
		int32 res = VkApi.AllocateDescriptorSets(mDevice, &ai, &set);
		if (res != VkConst.SUCCESS) { set = 0; return Fail("vkAllocateDescriptorSets", res); }
		return true;
	}

	// Writes whole buffers into consecutive storage buffer bindings of a set, starting at firstBinding.
	public void WriteStorageBuffers(VkHandle set, uint32 firstBinding, VkBuffer* bufs, int count)
	{
		var infos = scope VkDescriptorBufferInfo[count];
		var writes = scope VkWriteDescriptorSet[count];
		for (int i < count)
		{
			infos[i] = default;
			infos[i].buffer = bufs[i].buffer;
			infos[i].offset = 0;
			infos[i].range = VkConst.WHOLE_SIZE;
			writes[i] = default;
			writes[i].sType = VkConst.ST_WRITE_DESCRIPTOR_SET;
			writes[i].dstSet = set;
			writes[i].dstBinding = firstBinding + (uint32)i;
			writes[i].dstArrayElement = 0;
			writes[i].descriptorCount = 1;
			writes[i].descriptorType = VkConst.DESC_STORAGE_BUFFER;
			writes[i].pBufferInfo = &infos[i];
		}
		VkApi.UpdateDescriptorSets(mDevice, (uint32)count, writes.CArray(), 0, null);
	}

	// ---- stage 2 additions: texel buffer views, uniform buffer / texel buffer descriptors, pool reset ----

	public bool CreateBufferView(VkBuffer b, uint32 format, out VkHandle view)
	{
		view = 0;
		VkBufferViewCreateInfo ci = default;
		ci.sType = VkConst.ST_BUFFER_VIEW_CREATE_INFO;
		ci.buffer = b.buffer;
		ci.format = format;
		ci.offset = 0;
		ci.range = b.size;
		int32 res = VkApi.CreateBufferView(mDevice, &ci, null, &view);
		if (res != VkConst.SUCCESS) { view = 0; return Fail("vkCreateBufferView", res); }
		mViews.Add(view);
		return true;
	}

	// Pool that also supports uniform texel buffers; sets can be recycled with ResetPool.
	public bool CreateDescriptorPoolEx(uint32 maxSets, uint32 storageBuffers, uint32 uniformBuffers, uint32 texelBuffers, out VkHandle pool)
	{
		pool = 0;
		if (mDevice == null) return Fail("no device");
		VkDescriptorPoolSize[3] sizes = default;
		uint32 n = 0;
		if (storageBuffers > 0) { sizes[n].type = VkConst.DESC_STORAGE_BUFFER; sizes[n].descriptorCount = storageBuffers; n++; }
		if (uniformBuffers > 0) { sizes[n].type = VkConst.DESC_UNIFORM_BUFFER; sizes[n].descriptorCount = uniformBuffers; n++; }
		if (texelBuffers > 0) { sizes[n].type = VkConst.DESC_UNIFORM_TEXEL_BUFFER; sizes[n].descriptorCount = texelBuffers; n++; }
		VkDescriptorPoolCreateInfo ci = default;
		ci.sType = VkConst.ST_DESCRIPTOR_POOL_CREATE_INFO;
		ci.maxSets = maxSets;
		ci.poolSizeCount = n;
		ci.pPoolSizes = &sizes[0];
		int32 res = VkApi.CreateDescriptorPool(mDevice, &ci, null, &pool);
		if (res != VkConst.SUCCESS) { pool = 0; return Fail("vkCreateDescriptorPool", res); }
		mPools.Add(pool);
		return true;
	}

	public bool ResetPool(VkHandle pool)
	{
		int32 res = VkApi.ResetDescriptorPool(mDevice, pool, 0);
		if (res != VkConst.SUCCESS) return Fail("vkResetDescriptorPool", res);
		return true;
	}

	// Writes a buffer range into one binding (type: DESC_STORAGE_BUFFER or DESC_UNIFORM_BUFFER).
	public void WriteBinding(VkHandle set, uint32 binding, uint32 type, VkBuffer buf, uint64 offset, uint64 range)
	{
		VkDescriptorBufferInfo info = default;
		info.buffer = buf.buffer;
		info.offset = offset;
		info.range = range;
		VkWriteDescriptorSet w = default;
		w.sType = VkConst.ST_WRITE_DESCRIPTOR_SET;
		w.dstSet = set;
		w.dstBinding = binding;
		w.descriptorCount = 1;
		w.descriptorType = type;
		w.pBufferInfo = &info;
		VkApi.UpdateDescriptorSets(mDevice, 1, &w, 0, null);
	}

	public void WriteTexelBuffer(VkHandle set, uint32 binding, VkHandle view)
	{
		VkHandle v = view;
		VkWriteDescriptorSet w = default;
		w.sType = VkConst.ST_WRITE_DESCRIPTOR_SET;
		w.dstSet = set;
		w.dstBinding = binding;
		w.descriptorCount = 1;
		w.descriptorType = VkConst.DESC_UNIFORM_TEXEL_BUFFER;
		w.pTexelBufferView = &v;
		VkApi.UpdateDescriptorSets(mDevice, 1, &w, 0, null);
	}

	// Raw-memory mapped pointer of a host visible buffer (Upload / Readback kinds)
	public void* MappedPtr(VkBuffer b) => b.mapped;

	// ---- command recording (one reusable primary command buffer, one queue) -----------------------------

	public bool BeginCommands()
	{
		if (Broken) return Fail("a previous submission failed or timed out; GPU work is disabled");
		int32 res = VkApi.ResetCommandBuffer(mCmd, 0);
		if (res != VkConst.SUCCESS) return Fail("vkResetCommandBuffer", res);
		VkCommandBufferBeginInfo bi = default;
		bi.sType = VkConst.ST_COMMAND_BUFFER_BEGIN_INFO;
		bi.flags = VkConst.COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT;
		res = VkApi.BeginCommandBuffer(mCmd, &bi);
		if (res != VkConst.SUCCESS) return Fail("vkBeginCommandBuffer", res);
		if (HasTimestamps) VkApi.CmdResetQueryPool(mCmd, mQueryPool, (uint32)(Slot * 2), 2);
		return true;
	}

	public void CmdBind(VkPipe pipe, VkHandle* sets, int setCount)
	{
		VkApi.CmdBindPipeline(mCmd, VkConst.PIPELINE_BIND_POINT_COMPUTE, pipe.pipeline);
		if (setCount > 0)
			VkApi.CmdBindDescriptorSets(mCmd, VkConst.PIPELINE_BIND_POINT_COMPUTE, pipe.layout, 0, (uint32)setCount, sets, 0, null);
	}

	public void CmdPush(VkPipe pipe, void* data, uint32 bytes, uint32 offset = 0)
	{
		VkApi.CmdPushConstants(mCmd, pipe.layout, VkConst.STAGE_COMPUTE, offset, bytes, data);
	}

	public void CmdDispatch(uint32 x, uint32 y = 1, uint32 z = 1)
	{
		VkApi.CmdDispatch(mCmd, x, y, z);
	}

	public void CmdCopy(VkBuffer src, VkBuffer dst, uint64 bytes, uint64 srcOffset = 0, uint64 dstOffset = 0)
	{
		VkBufferCopy r = default;
		r.srcOffset = srcOffset;
		r.dstOffset = dstOffset;
		r.size = bytes;
		VkApi.CmdCopyBuffer(mCmd, src.buffer, dst.buffer, 1, &r);
	}

	public void CmdFill(VkBuffer b, uint32 value)
	{
		VkApi.CmdFillBuffer(mCmd, b.buffer, 0, VkConst.WHOLE_SIZE, value);
	}

	// Global memory barrier (sync1): everything in (srcStage, srcAccess) before everything in (dstStage, dstAccess).
	public void CmdBarrier(uint32 srcStage, uint32 srcAccess, uint32 dstStage, uint32 dstAccess)
	{
		VkMemoryBarrier mb = default;
		mb.sType = VkConst.ST_MEMORY_BARRIER;
		mb.srcAccessMask = srcAccess;
		mb.dstAccessMask = dstAccess;
		VkApi.CmdPipelineBarrier(mCmd, srcStage, dstStage, 0, 1, &mb, 0, null, 0, null);
	}

	// query 0 = start, 1 = end
	public void CmdTimestamp(uint32 query, uint32 stage)
	{
		if (HasTimestamps) VkApi.CmdWriteTimestamp(mCmd, stage, mQueryPool, (uint32)(Slot * 2) + query);
	}

	// Ends the command buffer, submits it and waits on the fence (timeout in milliseconds).
	public bool SubmitAndWait(uint32 timeoutMs = 10000)
	{
		if (!Submit()) return false;
		return WaitFence(timeoutMs);
	}

	// Ends and submits the command buffer without waiting (WaitFence later).
	public bool Submit()
	{
		Step("vkEndCommandBuffer / vkQueueSubmit");
		int32 res = VkApi.EndCommandBuffer(mCmd);
		if (res != VkConst.SUCCESS) return Fail("vkEndCommandBuffer", res);
		VkHandle fence = mFence;
		res = VkApi.ResetFences(mDevice, 1, &fence);
		if (res != VkConst.SUCCESS) return Fail("vkResetFences", res);
		void* cmd = mCmd;
		VkSubmitInfo si = default;
		si.sType = VkConst.ST_SUBMIT_INFO;
		si.commandBufferCount = 1;
		si.pCommandBuffers = &cmd;
		res = VkApi.QueueSubmit(mQueue, 1, &si, mFence);
		if (res != VkConst.SUCCESS) { Broken = true; return Fail("vkQueueSubmit", res); }
		mSubmitted[Slot] = true;
		return true;
	}

	// true when the last Submit of that slot has finished (or nothing was submitted)
	public bool SlotDone(int slot)
	{
		if (!mSubmitted[slot]) return true;
		return VkApi.GetFenceStatus(mDevice, mFences[slot]) == VkConst.SUCCESS;
	}

	// Waits for the last Submit: polls for a short while first (the blocking wait costs about a millisecond of wake-up latency).
	public bool WaitFence(uint32 timeoutMs = 10000) => WaitSlot(Slot, timeoutMs);

	// VK_TIMEOUT_MS=<ms> raises the fence timeout (a software Vulkan driver compiles the 200 KB ubershader for many seconds)
	static uint32 sTimeoutOverride;
	static bool sTimeoutRead;
	static uint32 EffectiveTimeout(uint32 ms)
	{
		if (!sTimeoutRead)
		{
			sTimeoutRead = true;
			String e = scope .();
			if (Environment.GetEnvironmentVariable("VK_TIMEOUT_MS", e) case .Ok) sTimeoutOverride = (uint32)int.Parse(e).GetValueOrDefault();
		}
		return Math.Max(ms, sTimeoutOverride);
	}

	public bool WaitSlot(int slot, uint32 timeoutMsIn = 10000)
	{
		let timeoutMs = EffectiveTimeout(timeoutMsIn);
		Step("vkWaitForFences");
		if (!mSubmitted[slot]) return true;
		VkHandle fence = mFences[slot];
		int64 t0 = Internal.GetTickCountMicro();
		while (Internal.GetTickCountMicro() - t0 < 3000)
		{
			if (VkApi.GetFenceStatus(mDevice, fence) == VkConst.SUCCESS) return true;
		}
		int32 res = VkApi.WaitForFences(mDevice, 1, &fence, 1, (uint64)timeoutMs * 1000000UL);
		if (res == VkConst.TIMEOUT) { Broken = true; return Fail(scope $"vkWaitForFences timed out after {timeoutMs} ms (GPU hang?)"); }
		if (res != VkConst.SUCCESS) { Broken = true; return Fail("vkWaitForFences", res); }
		return true;
	}


	// GPU time between timestamp 0 and 1 of the last submission, in milliseconds; false if unavailable.
	public bool GetGpuTimeMs(out double ms) => GetSlotGpuTimeMs(Slot, out ms);

	public bool GetSlotGpuTimeMs(int slot, out double ms)
	{
		ms = 0;
		if (!HasTimestamps) return false;
		uint64[2] ts = default;
		// VK_QUERY_RESULT_64_BIT (1) | VK_QUERY_RESULT_WAIT_BIT (2)
		int32 res = VkApi.GetQueryPoolResults(mDevice, mQueryPool, (uint32)(slot * 2), 2, 16, &ts[0], 8, 3);
		if (res != VkConst.SUCCESS) return false;
		let ticks = (ts[1] - ts[0]) & mTsMask;
		ms = (double)ticks * (double)TimestampPeriodNs / 1000000.0;
		return true;
	}

	// ---- teardown --------------------------------------------------------------------------------------

	void DestroyDeviceObjects()
	{
		if (mDevice == null) return;
		if (VkApi.DeviceWaitIdle != null) VkApi.DeviceWaitIdle(mDevice);
		for (let p in mPipes)
		{
			VkApi.DestroyPipeline(mDevice, p.pipeline, null);
			VkApi.DestroyPipelineLayout(mDevice, p.layout, null);
			delete p;
		}
		mPipes.Clear();
		for (let s in mShaders) VkApi.DestroyShaderModule(mDevice, s, null);
		mShaders.Clear();
		for (let p in mPools) VkApi.DestroyDescriptorPool(mDevice, p, null); // frees the sets allocated from it
		mPools.Clear();
		for (let v in mViews) VkApi.DestroyBufferView(mDevice, v, null);
		mViews.Clear();
		for (let l in mSetLayouts) VkApi.DestroyDescriptorSetLayout(mDevice, l, null);
		mSetLayouts.Clear();
		for (let b in mBuffers)
		{
			if (b.mapped != null && !b.imported) VkApi.UnmapMemory(mDevice, b.memory);
			VkApi.DestroyBuffer(mDevice, b.buffer, null);
			VkApi.FreeMemory(mDevice, b.memory, null);
			delete b;
		}
		mBuffers.Clear();
		if (mQueryPool != 0) { VkApi.DestroyQueryPool(mDevice, mQueryPool, null); mQueryPool = 0; }
		for (int i < MaxSlots)
		{
			if (mFences[i] != 0) { VkApi.DestroyFence(mDevice, mFences[i], null); mFences[i] = 0; }
			mSubmitted[i] = false;
			mCmds[i] = null;
		}
		if (mCmdPool != 0) { VkApi.DestroyCommandPool(mDevice, mCmdPool, null); mCmdPool = 0; } // frees the command buffers
		mQueue = null;
		VkApi.DestroyDevice(mDevice, null);
		mDevice = null;
		HasTimestamps = false;
	}

	public void Destroy()
	{
		DestroyDeviceObjects();
		if (mInstance != null)
		{
			if (mMessenger != 0 && VkApi.DestroyDebugUtilsMessenger != null) VkApi.DestroyDebugUtilsMessenger(mInstance, mMessenger, null);
			mMessenger = 0;
			VkApi.DestroyInstance(mInstance, null);
			mInstance = null;
		}
	}
}
