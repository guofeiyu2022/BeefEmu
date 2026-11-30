// Dynamic loader for vulkan-1.dll: LoadLibraryA + vkGetInstanceProcAddr, then every entry point is fetched by name.
// No link-time dependency on a Vulkan import library, so the exe starts (and reports cleanly) without any Vulkan runtime.
using System;

namespace BeefEmu.Vk;

typealias VkHandle = uint64; // non-dispatchable handle (64-bit ABI)

// Calling convention: on x64 Windows every convention collapses into the single Microsoft x64 one.
static class VkFn
{
	public typealias GetInstanceProcAddr = function [CallingConvention(.Stdcall)] void*(void* instance, char8* name);
	public typealias GetDeviceProcAddr = function [CallingConvention(.Stdcall)] void*(void* device, char8* name);
	public typealias EnumerateInstanceVersion = function [CallingConvention(.Stdcall)] int32(uint32* version);
	public typealias EnumerateInstanceExtensionProperties = function [CallingConvention(.Stdcall)] int32(char8* layer, uint32* count, VkExtensionProperties* props);
	public typealias EnumerateInstanceLayerProperties = function [CallingConvention(.Stdcall)] int32(uint32* count, VkLayerProperties* props);
	public typealias CreateInstance = function [CallingConvention(.Stdcall)] int32(VkInstanceCreateInfo* ci, void* alloc, void** instance);
	public typealias DestroyInstance = function [CallingConvention(.Stdcall)] void(void* instance, void* alloc);
	public typealias EnumeratePhysicalDevices = function [CallingConvention(.Stdcall)] int32(void* instance, uint32* count, void** devices);
	public typealias GetPhysicalDeviceProperties = function [CallingConvention(.Stdcall)] void(void* pd, VkPhysicalDeviceProperties* props);
	public typealias GetPhysicalDeviceProperties2 = function [CallingConvention(.Stdcall)] void(void* pd, VkPhysicalDeviceProperties2* props);
	public typealias GetPhysicalDeviceFeatures2 = function [CallingConvention(.Stdcall)] void(void* pd, VkPhysicalDeviceFeatures2* feats);
	public typealias GetPhysicalDeviceQueueFamilyProperties = function [CallingConvention(.Stdcall)] void(void* pd, uint32* count, VkQueueFamilyProperties* props);
	public typealias GetPhysicalDeviceMemoryProperties = function [CallingConvention(.Stdcall)] void(void* pd, VkPhysicalDeviceMemoryProperties* props);
	public typealias EnumerateDeviceExtensionProperties = function [CallingConvention(.Stdcall)] int32(void* pd, char8* layer, uint32* count, VkExtensionProperties* props);
	public typealias CreateDebugUtilsMessenger = function [CallingConvention(.Stdcall)] int32(void* instance, VkDebugUtilsMessengerCreateInfoEXT* ci, void* alloc, VkHandle* messenger);
	public typealias DestroyDebugUtilsMessenger = function [CallingConvention(.Stdcall)] void(void* instance, VkHandle messenger, void* alloc);
	public typealias DebugUtilsMessengerCallback = function [CallingConvention(.Stdcall)] uint32(uint32 severity, uint32 types, VkDebugUtilsMessengerCallbackDataEXT* data, void* user);
	public typealias CreateDevice = function [CallingConvention(.Stdcall)] int32(void* pd, VkDeviceCreateInfo* ci, void* alloc, void** device);

	public typealias DestroyDevice = function [CallingConvention(.Stdcall)] void(void* device, void* alloc);
	public typealias GetDeviceQueue = function [CallingConvention(.Stdcall)] void(void* device, uint32 family, uint32 index, void** queue);
	public typealias DeviceWaitIdle = function [CallingConvention(.Stdcall)] int32(void* device);
	public typealias QueueSubmit = function [CallingConvention(.Stdcall)] int32(void* queue, uint32 count, VkSubmitInfo* submits, VkHandle fence);
	public typealias QueueWaitIdle = function [CallingConvention(.Stdcall)] int32(void* queue);
	public typealias AllocateMemory = function [CallingConvention(.Stdcall)] int32(void* device, VkMemoryAllocateInfo* ai, void* alloc, VkHandle* mem);
	public typealias FreeMemory = function [CallingConvention(.Stdcall)] void(void* device, VkHandle mem, void* alloc);
	public typealias MapMemory = function [CallingConvention(.Stdcall)] int32(void* device, VkHandle mem, uint64 offset, uint64 size, uint32 flags, void** data);
	public typealias UnmapMemory = function [CallingConvention(.Stdcall)] void(void* device, VkHandle mem);
	public typealias FlushMappedMemoryRanges = function [CallingConvention(.Stdcall)] int32(void* device, uint32 count, VkMappedMemoryRange* ranges);
	public typealias InvalidateMappedMemoryRanges = function [CallingConvention(.Stdcall)] int32(void* device, uint32 count, VkMappedMemoryRange* ranges);
	public typealias BindBufferMemory = function [CallingConvention(.Stdcall)] int32(void* device, VkHandle buffer, VkHandle mem, uint64 offset);
	public typealias GetBufferMemoryRequirements = function [CallingConvention(.Stdcall)] void(void* device, VkHandle buffer, VkMemoryRequirements* req);
	public typealias GetMemoryHostPointerProperties = function [CallingConvention(.Stdcall)] int32(void* device, uint32 handleType, void* hostPointer, VkMemoryHostPointerProperties* props);
	public typealias CreateFence = function [CallingConvention(.Stdcall)] int32(void* device, VkFenceCreateInfo* ci, void* alloc, VkHandle* fence);
	public typealias DestroyFence = function [CallingConvention(.Stdcall)] void(void* device, VkHandle fence, void* alloc);
	public typealias ResetFences = function [CallingConvention(.Stdcall)] int32(void* device, uint32 count, VkHandle* fences);
	public typealias GetFenceStatus = function [CallingConvention(.Stdcall)] int32(void* device, VkHandle fence);
	public typealias WaitForFences = function [CallingConvention(.Stdcall)] int32(void* device, uint32 count, VkHandle* fences, uint32 waitAll, uint64 timeout);
	public typealias CreateQueryPool = function [CallingConvention(.Stdcall)] int32(void* device, VkQueryPoolCreateInfo* ci, void* alloc, VkHandle* pool);
	public typealias DestroyQueryPool = function [CallingConvention(.Stdcall)] void(void* device, VkHandle pool, void* alloc);
	public typealias GetQueryPoolResults = function [CallingConvention(.Stdcall)] int32(void* device, VkHandle pool, uint32 first, uint32 count, uint dataSize, void* data, uint64 stride, uint32 flags);
	public typealias CreateBuffer = function [CallingConvention(.Stdcall)] int32(void* device, VkBufferCreateInfo* ci, void* alloc, VkHandle* buffer);
	public typealias DestroyBuffer = function [CallingConvention(.Stdcall)] void(void* device, VkHandle buffer, void* alloc);
	public typealias CreateShaderModule = function [CallingConvention(.Stdcall)] int32(void* device, VkShaderModuleCreateInfo* ci, void* alloc, VkHandle* module);
	public typealias DestroyShaderModule = function [CallingConvention(.Stdcall)] void(void* device, VkHandle module, void* alloc);
	public typealias CreateDescriptorSetLayout = function [CallingConvention(.Stdcall)] int32(void* device, VkDescriptorSetLayoutCreateInfo* ci, void* alloc, VkHandle* layout);
	public typealias DestroyDescriptorSetLayout = function [CallingConvention(.Stdcall)] void(void* device, VkHandle layout, void* alloc);
	public typealias CreatePipelineLayout = function [CallingConvention(.Stdcall)] int32(void* device, VkPipelineLayoutCreateInfo* ci, void* alloc, VkHandle* layout);
	public typealias DestroyPipelineLayout = function [CallingConvention(.Stdcall)] void(void* device, VkHandle layout, void* alloc);
	public typealias CreateComputePipelines = function [CallingConvention(.Stdcall)] int32(void* device, VkHandle cache, uint32 count, VkComputePipelineCreateInfo* cis, void* alloc, VkHandle* pipelines);
	public typealias DestroyPipeline = function [CallingConvention(.Stdcall)] void(void* device, VkHandle pipeline, void* alloc);
	public typealias CreateDescriptorPool = function [CallingConvention(.Stdcall)] int32(void* device, VkDescriptorPoolCreateInfo* ci, void* alloc, VkHandle* pool);
	public typealias DestroyDescriptorPool = function [CallingConvention(.Stdcall)] void(void* device, VkHandle pool, void* alloc);
	public typealias CreateBufferView = function [CallingConvention(.Stdcall)] int32(void* device, VkBufferViewCreateInfo* ci, void* alloc, VkHandle* view);
	public typealias DestroyBufferView = function [CallingConvention(.Stdcall)] void(void* device, VkHandle view, void* alloc);
	public typealias ResetDescriptorPool = function [CallingConvention(.Stdcall)] int32(void* device, VkHandle pool, uint32 flags);
	public typealias AllocateDescriptorSets = function [CallingConvention(.Stdcall)] int32(void* device, VkDescriptorSetAllocateInfo* ai, VkHandle* sets);
	public typealias UpdateDescriptorSets = function [CallingConvention(.Stdcall)] void(void* device, uint32 writeCount, VkWriteDescriptorSet* writes, uint32 copyCount, void* copies);
	public typealias CreateCommandPool = function [CallingConvention(.Stdcall)] int32(void* device, VkCommandPoolCreateInfo* ci, void* alloc, VkHandle* pool);
	public typealias DestroyCommandPool = function [CallingConvention(.Stdcall)] void(void* device, VkHandle pool, void* alloc);
	public typealias AllocateCommandBuffers = function [CallingConvention(.Stdcall)] int32(void* device, VkCommandBufferAllocateInfo* ai, void** cmds);
	public typealias BeginCommandBuffer = function [CallingConvention(.Stdcall)] int32(void* cmd, VkCommandBufferBeginInfo* bi);
	public typealias EndCommandBuffer = function [CallingConvention(.Stdcall)] int32(void* cmd);
	public typealias ResetCommandBuffer = function [CallingConvention(.Stdcall)] int32(void* cmd, uint32 flags);
	public typealias CmdBindPipeline = function [CallingConvention(.Stdcall)] void(void* cmd, uint32 bindPoint, VkHandle pipeline);
	public typealias CmdBindDescriptorSets = function [CallingConvention(.Stdcall)] void(void* cmd, uint32 bindPoint, VkHandle layout, uint32 firstSet, uint32 count, VkHandle* sets, uint32 dynCount, uint32* dynOffsets);
	public typealias CmdPushConstants = function [CallingConvention(.Stdcall)] void(void* cmd, VkHandle layout, uint32 stages, uint32 offset, uint32 size, void* values);
	public typealias CmdDispatch = function [CallingConvention(.Stdcall)] void(void* cmd, uint32 x, uint32 y, uint32 z);
	public typealias CmdCopyBuffer = function [CallingConvention(.Stdcall)] void(void* cmd, VkHandle src, VkHandle dst, uint32 count, VkBufferCopy* regions);
	public typealias CmdFillBuffer = function [CallingConvention(.Stdcall)] void(void* cmd, VkHandle buffer, uint64 offset, uint64 size, uint32 data);
	public typealias CmdPipelineBarrier = function [CallingConvention(.Stdcall)] void(void* cmd, uint32 srcStage, uint32 dstStage, uint32 depFlags, uint32 memCount, VkMemoryBarrier* mem, uint32 bufCount, void* buf, uint32 imgCount, void* img);
	public typealias CmdResetQueryPool = function [CallingConvention(.Stdcall)] void(void* cmd, VkHandle pool, uint32 first, uint32 count);
	public typealias CmdWriteTimestamp = function [CallingConvention(.Stdcall)] void(void* cmd, uint32 stage, VkHandle pool, uint32 query);
}

static class VkApi
{
	[Import("kernel32.lib"), CLink, CallingConvention(.Stdcall)] static extern void* LoadLibraryA(char8* name);
	[Import("kernel32.lib"), CLink, CallingConvention(.Stdcall)] static extern void* GetProcAddress(void* module, char8* name);
	[Import("kernel32.lib"), CLink, CallingConvention(.Stdcall)] static extern int32 FreeLibrary(void* module);

	static void* sLib;
	public static VkFn.GetInstanceProcAddr gipa;
	public static VkFn.GetDeviceProcAddr gdpa;

	// global
	public static VkFn.EnumerateInstanceVersion EnumerateInstanceVersion;
	public static VkFn.EnumerateInstanceExtensionProperties EnumerateInstanceExtensionProperties;
	public static VkFn.EnumerateInstanceLayerProperties EnumerateInstanceLayerProperties;
	public static VkFn.CreateInstance CreateInstance;
	// instance
	public static VkFn.DestroyInstance DestroyInstance;
	public static VkFn.EnumeratePhysicalDevices EnumeratePhysicalDevices;
	public static VkFn.GetPhysicalDeviceProperties GetPhysicalDeviceProperties;
	public static VkFn.GetPhysicalDeviceProperties2 GetPhysicalDeviceProperties2;
	public static VkFn.GetPhysicalDeviceFeatures2 GetPhysicalDeviceFeatures2;
	public static VkFn.GetPhysicalDeviceQueueFamilyProperties GetPhysicalDeviceQueueFamilyProperties;
	public static VkFn.GetPhysicalDeviceMemoryProperties GetPhysicalDeviceMemoryProperties;
	public static VkFn.EnumerateDeviceExtensionProperties EnumerateDeviceExtensionProperties;
	public static VkFn.CreateDevice CreateDevice;
	public static VkFn.CreateDebugUtilsMessenger CreateDebugUtilsMessenger; // optional (VK_EXT_debug_utils)
	public static VkFn.DestroyDebugUtilsMessenger DestroyDebugUtilsMessenger;
	// device
	public static VkFn.DestroyDevice DestroyDevice;
	public static VkFn.GetDeviceQueue GetDeviceQueue;
	public static VkFn.DeviceWaitIdle DeviceWaitIdle;
	public static VkFn.QueueSubmit QueueSubmit;
	public static VkFn.QueueWaitIdle QueueWaitIdle;
	public static VkFn.AllocateMemory AllocateMemory;
	public static VkFn.FreeMemory FreeMemory;
	public static VkFn.MapMemory MapMemory;
	public static VkFn.UnmapMemory UnmapMemory;
	public static VkFn.FlushMappedMemoryRanges FlushMappedMemoryRanges;
	public static VkFn.InvalidateMappedMemoryRanges InvalidateMappedMemoryRanges;
	public static VkFn.BindBufferMemory BindBufferMemory;
	public static VkFn.GetBufferMemoryRequirements GetBufferMemoryRequirements;
	public static VkFn.GetMemoryHostPointerProperties GetMemoryHostPointerProperties; // optional (VK_EXT_external_memory_host)
	public static VkFn.CreateFence CreateFence;
	public static VkFn.DestroyFence DestroyFence;
	public static VkFn.ResetFences ResetFences;
	public static VkFn.GetFenceStatus GetFenceStatus;
	public static VkFn.WaitForFences WaitForFences;
	public static VkFn.CreateQueryPool CreateQueryPool;
	public static VkFn.DestroyQueryPool DestroyQueryPool;
	public static VkFn.GetQueryPoolResults GetQueryPoolResults;
	public static VkFn.CreateBuffer CreateBuffer;
	public static VkFn.DestroyBuffer DestroyBuffer;
	public static VkFn.CreateShaderModule CreateShaderModule;
	public static VkFn.DestroyShaderModule DestroyShaderModule;
	public static VkFn.CreateDescriptorSetLayout CreateDescriptorSetLayout;
	public static VkFn.DestroyDescriptorSetLayout DestroyDescriptorSetLayout;
	public static VkFn.CreatePipelineLayout CreatePipelineLayout;
	public static VkFn.DestroyPipelineLayout DestroyPipelineLayout;
	public static VkFn.CreateComputePipelines CreateComputePipelines;
	public static VkFn.DestroyPipeline DestroyPipeline;
	public static VkFn.CreateDescriptorPool CreateDescriptorPool;
	public static VkFn.DestroyDescriptorPool DestroyDescriptorPool;
	public static VkFn.CreateBufferView CreateBufferView;
	public static VkFn.DestroyBufferView DestroyBufferView;
	public static VkFn.ResetDescriptorPool ResetDescriptorPool;
	public static VkFn.AllocateDescriptorSets AllocateDescriptorSets;
	public static VkFn.UpdateDescriptorSets UpdateDescriptorSets;
	public static VkFn.CreateCommandPool CreateCommandPool;
	public static VkFn.DestroyCommandPool DestroyCommandPool;
	public static VkFn.AllocateCommandBuffers AllocateCommandBuffers;
	public static VkFn.BeginCommandBuffer BeginCommandBuffer;
	public static VkFn.EndCommandBuffer EndCommandBuffer;
	public static VkFn.ResetCommandBuffer ResetCommandBuffer;
	public static VkFn.CmdBindPipeline CmdBindPipeline;
	public static VkFn.CmdBindDescriptorSets CmdBindDescriptorSets;
	public static VkFn.CmdPushConstants CmdPushConstants;
	public static VkFn.CmdDispatch CmdDispatch;
	public static VkFn.CmdCopyBuffer CmdCopyBuffer;
	public static VkFn.CmdFillBuffer CmdFillBuffer;
	public static VkFn.CmdPipelineBarrier CmdPipelineBarrier;
	public static VkFn.CmdResetQueryPool CmdResetQueryPool;
	public static VkFn.CmdWriteTimestamp CmdWriteTimestamp;

	public static bool IsLoaded => gipa != null;
	public static bool InstanceLoaded => CreateDevice != null && gdpa != null;
	public static bool DeviceLoaded => CmdDispatch != null;

	// Loads vulkan-1.dll and the global entry points. Returns false (with a readable reason) when the loader is missing.
	public static bool LoadLoader(String err)
	{
		if (gipa != null) return true;
		sLib = LoadLibraryA("vulkan-1.dll");
		if (sLib == null)
		{
			err.Set("vulkan-1.dll could not be loaded (no Vulkan loader installed)");
			return false;
		}
		void* p = GetProcAddress(sLib, "vkGetInstanceProcAddr");
		if (p == null)
		{
			err.Set("vulkan-1.dll does not export vkGetInstanceProcAddr");
			sLib = null;
			return false;
		}
		gipa = (VkFn.GetInstanceProcAddr)p;
		// vkEnumerateInstanceVersion is missing on a 1.0 loader: that is not an error
		EnumerateInstanceVersion = (VkFn.EnumerateInstanceVersion)gipa(null, "vkEnumerateInstanceVersion");
		EnumerateInstanceExtensionProperties = (VkFn.EnumerateInstanceExtensionProperties)gipa(null, "vkEnumerateInstanceExtensionProperties");
		EnumerateInstanceLayerProperties = (VkFn.EnumerateInstanceLayerProperties)gipa(null, "vkEnumerateInstanceLayerProperties");
		CreateInstance = (VkFn.CreateInstance)gipa(null, "vkCreateInstance");
		if (EnumerateInstanceExtensionProperties == null || EnumerateInstanceLayerProperties == null || CreateInstance == null)
		{
			err.Set("vulkan-1.dll: global entry points (vkCreateInstance, ...) missing");
			gipa = null;
			return false;
		}
		return true;
	}

	static bool Need(void* p, StringView name, String err)
	{
		if (p != null) return true;
		if (err.IsEmpty) err.AppendF("Vulkan entry point {} is missing", name);
		return false;
	}

	// Instance-level functions; also fetches vkGetDeviceProcAddr.
	public static bool LoadInstance(void* instance, String err)
	{
		bool ok = true;
		DestroyInstance = (VkFn.DestroyInstance)gipa(instance, "vkDestroyInstance"); ok &= Need((void*)DestroyInstance, "vkDestroyInstance", err);
		EnumeratePhysicalDevices = (VkFn.EnumeratePhysicalDevices)gipa(instance, "vkEnumeratePhysicalDevices"); ok &= Need((void*)EnumeratePhysicalDevices, "vkEnumeratePhysicalDevices", err);
		GetPhysicalDeviceProperties = (VkFn.GetPhysicalDeviceProperties)gipa(instance, "vkGetPhysicalDeviceProperties"); ok &= Need((void*)GetPhysicalDeviceProperties, "vkGetPhysicalDeviceProperties", err);
		GetPhysicalDeviceProperties2 = (VkFn.GetPhysicalDeviceProperties2)gipa(instance, "vkGetPhysicalDeviceProperties2"); ok &= Need((void*)GetPhysicalDeviceProperties2, "vkGetPhysicalDeviceProperties2", err);
		GetPhysicalDeviceFeatures2 = (VkFn.GetPhysicalDeviceFeatures2)gipa(instance, "vkGetPhysicalDeviceFeatures2"); ok &= Need((void*)GetPhysicalDeviceFeatures2, "vkGetPhysicalDeviceFeatures2", err);
		GetPhysicalDeviceQueueFamilyProperties = (VkFn.GetPhysicalDeviceQueueFamilyProperties)gipa(instance, "vkGetPhysicalDeviceQueueFamilyProperties"); ok &= Need((void*)GetPhysicalDeviceQueueFamilyProperties, "vkGetPhysicalDeviceQueueFamilyProperties", err);
		GetPhysicalDeviceMemoryProperties = (VkFn.GetPhysicalDeviceMemoryProperties)gipa(instance, "vkGetPhysicalDeviceMemoryProperties"); ok &= Need((void*)GetPhysicalDeviceMemoryProperties, "vkGetPhysicalDeviceMemoryProperties", err);
		EnumerateDeviceExtensionProperties = (VkFn.EnumerateDeviceExtensionProperties)gipa(instance, "vkEnumerateDeviceExtensionProperties"); ok &= Need((void*)EnumerateDeviceExtensionProperties, "vkEnumerateDeviceExtensionProperties", err);
		CreateDevice = (VkFn.CreateDevice)gipa(instance, "vkCreateDevice"); ok &= Need((void*)CreateDevice, "vkCreateDevice", err);
		CreateDebugUtilsMessenger = (VkFn.CreateDebugUtilsMessenger)gipa(instance, "vkCreateDebugUtilsMessengerEXT");
		DestroyDebugUtilsMessenger = (VkFn.DestroyDebugUtilsMessenger)gipa(instance, "vkDestroyDebugUtilsMessengerEXT");
		gdpa = (VkFn.GetDeviceProcAddr)gipa(instance, "vkGetDeviceProcAddr"); ok &= Need((void*)gdpa, "vkGetDeviceProcAddr", err);
		return ok;
	}

	// Device-level functions through vkGetDeviceProcAddr (skips the loader trampoline).
	public static bool LoadDevice(void* device, String err)
	{
		bool ok = true;
		DestroyDevice = (VkFn.DestroyDevice)gdpa(device, "vkDestroyDevice"); ok &= Need((void*)DestroyDevice, "vkDestroyDevice", err);
		GetDeviceQueue = (VkFn.GetDeviceQueue)gdpa(device, "vkGetDeviceQueue"); ok &= Need((void*)GetDeviceQueue, "vkGetDeviceQueue", err);
		DeviceWaitIdle = (VkFn.DeviceWaitIdle)gdpa(device, "vkDeviceWaitIdle"); ok &= Need((void*)DeviceWaitIdle, "vkDeviceWaitIdle", err);
		QueueSubmit = (VkFn.QueueSubmit)gdpa(device, "vkQueueSubmit"); ok &= Need((void*)QueueSubmit, "vkQueueSubmit", err);
		QueueWaitIdle = (VkFn.QueueWaitIdle)gdpa(device, "vkQueueWaitIdle"); ok &= Need((void*)QueueWaitIdle, "vkQueueWaitIdle", err);
		AllocateMemory = (VkFn.AllocateMemory)gdpa(device, "vkAllocateMemory"); ok &= Need((void*)AllocateMemory, "vkAllocateMemory", err);
		FreeMemory = (VkFn.FreeMemory)gdpa(device, "vkFreeMemory"); ok &= Need((void*)FreeMemory, "vkFreeMemory", err);
		MapMemory = (VkFn.MapMemory)gdpa(device, "vkMapMemory"); ok &= Need((void*)MapMemory, "vkMapMemory", err);
		UnmapMemory = (VkFn.UnmapMemory)gdpa(device, "vkUnmapMemory"); ok &= Need((void*)UnmapMemory, "vkUnmapMemory", err);
		FlushMappedMemoryRanges = (VkFn.FlushMappedMemoryRanges)gdpa(device, "vkFlushMappedMemoryRanges"); ok &= Need((void*)FlushMappedMemoryRanges, "vkFlushMappedMemoryRanges", err);
		InvalidateMappedMemoryRanges = (VkFn.InvalidateMappedMemoryRanges)gdpa(device, "vkInvalidateMappedMemoryRanges"); ok &= Need((void*)InvalidateMappedMemoryRanges, "vkInvalidateMappedMemoryRanges", err);
		BindBufferMemory = (VkFn.BindBufferMemory)gdpa(device, "vkBindBufferMemory"); ok &= Need((void*)BindBufferMemory, "vkBindBufferMemory", err);
		GetBufferMemoryRequirements = (VkFn.GetBufferMemoryRequirements)gdpa(device, "vkGetBufferMemoryRequirements"); ok &= Need((void*)GetBufferMemoryRequirements, "vkGetBufferMemoryRequirements", err);
		GetMemoryHostPointerProperties = (VkFn.GetMemoryHostPointerProperties)gdpa(device, "vkGetMemoryHostPointerPropertiesEXT");
		CreateFence = (VkFn.CreateFence)gdpa(device, "vkCreateFence"); ok &= Need((void*)CreateFence, "vkCreateFence", err);
		DestroyFence = (VkFn.DestroyFence)gdpa(device, "vkDestroyFence"); ok &= Need((void*)DestroyFence, "vkDestroyFence", err);
		ResetFences = (VkFn.ResetFences)gdpa(device, "vkResetFences"); ok &= Need((void*)ResetFences, "vkResetFences", err);
		GetFenceStatus = (VkFn.GetFenceStatus)gdpa(device, "vkGetFenceStatus"); ok &= Need((void*)GetFenceStatus, "vkGetFenceStatus", err);
		WaitForFences = (VkFn.WaitForFences)gdpa(device, "vkWaitForFences"); ok &= Need((void*)WaitForFences, "vkWaitForFences", err);
		CreateQueryPool = (VkFn.CreateQueryPool)gdpa(device, "vkCreateQueryPool"); ok &= Need((void*)CreateQueryPool, "vkCreateQueryPool", err);
		DestroyQueryPool = (VkFn.DestroyQueryPool)gdpa(device, "vkDestroyQueryPool"); ok &= Need((void*)DestroyQueryPool, "vkDestroyQueryPool", err);
		GetQueryPoolResults = (VkFn.GetQueryPoolResults)gdpa(device, "vkGetQueryPoolResults"); ok &= Need((void*)GetQueryPoolResults, "vkGetQueryPoolResults", err);
		CreateBuffer = (VkFn.CreateBuffer)gdpa(device, "vkCreateBuffer"); ok &= Need((void*)CreateBuffer, "vkCreateBuffer", err);
		DestroyBuffer = (VkFn.DestroyBuffer)gdpa(device, "vkDestroyBuffer"); ok &= Need((void*)DestroyBuffer, "vkDestroyBuffer", err);
		CreateShaderModule = (VkFn.CreateShaderModule)gdpa(device, "vkCreateShaderModule"); ok &= Need((void*)CreateShaderModule, "vkCreateShaderModule", err);
		DestroyShaderModule = (VkFn.DestroyShaderModule)gdpa(device, "vkDestroyShaderModule"); ok &= Need((void*)DestroyShaderModule, "vkDestroyShaderModule", err);
		CreateDescriptorSetLayout = (VkFn.CreateDescriptorSetLayout)gdpa(device, "vkCreateDescriptorSetLayout"); ok &= Need((void*)CreateDescriptorSetLayout, "vkCreateDescriptorSetLayout", err);
		DestroyDescriptorSetLayout = (VkFn.DestroyDescriptorSetLayout)gdpa(device, "vkDestroyDescriptorSetLayout"); ok &= Need((void*)DestroyDescriptorSetLayout, "vkDestroyDescriptorSetLayout", err);
		CreatePipelineLayout = (VkFn.CreatePipelineLayout)gdpa(device, "vkCreatePipelineLayout"); ok &= Need((void*)CreatePipelineLayout, "vkCreatePipelineLayout", err);
		DestroyPipelineLayout = (VkFn.DestroyPipelineLayout)gdpa(device, "vkDestroyPipelineLayout"); ok &= Need((void*)DestroyPipelineLayout, "vkDestroyPipelineLayout", err);
		CreateComputePipelines = (VkFn.CreateComputePipelines)gdpa(device, "vkCreateComputePipelines"); ok &= Need((void*)CreateComputePipelines, "vkCreateComputePipelines", err);
		DestroyPipeline = (VkFn.DestroyPipeline)gdpa(device, "vkDestroyPipeline"); ok &= Need((void*)DestroyPipeline, "vkDestroyPipeline", err);
		CreateDescriptorPool = (VkFn.CreateDescriptorPool)gdpa(device, "vkCreateDescriptorPool"); ok &= Need((void*)CreateDescriptorPool, "vkCreateDescriptorPool", err);
		DestroyDescriptorPool = (VkFn.DestroyDescriptorPool)gdpa(device, "vkDestroyDescriptorPool"); ok &= Need((void*)DestroyDescriptorPool, "vkDestroyDescriptorPool", err);
		CreateBufferView = (VkFn.CreateBufferView)gdpa(device, "vkCreateBufferView"); ok &= Need((void*)CreateBufferView, "vkCreateBufferView", err);
		DestroyBufferView = (VkFn.DestroyBufferView)gdpa(device, "vkDestroyBufferView"); ok &= Need((void*)DestroyBufferView, "vkDestroyBufferView", err);
		ResetDescriptorPool = (VkFn.ResetDescriptorPool)gdpa(device, "vkResetDescriptorPool"); ok &= Need((void*)ResetDescriptorPool, "vkResetDescriptorPool", err);
		AllocateDescriptorSets = (VkFn.AllocateDescriptorSets)gdpa(device, "vkAllocateDescriptorSets"); ok &= Need((void*)AllocateDescriptorSets, "vkAllocateDescriptorSets", err);
		UpdateDescriptorSets = (VkFn.UpdateDescriptorSets)gdpa(device, "vkUpdateDescriptorSets"); ok &= Need((void*)UpdateDescriptorSets, "vkUpdateDescriptorSets", err);
		CreateCommandPool = (VkFn.CreateCommandPool)gdpa(device, "vkCreateCommandPool"); ok &= Need((void*)CreateCommandPool, "vkCreateCommandPool", err);
		DestroyCommandPool = (VkFn.DestroyCommandPool)gdpa(device, "vkDestroyCommandPool"); ok &= Need((void*)DestroyCommandPool, "vkDestroyCommandPool", err);
		AllocateCommandBuffers = (VkFn.AllocateCommandBuffers)gdpa(device, "vkAllocateCommandBuffers"); ok &= Need((void*)AllocateCommandBuffers, "vkAllocateCommandBuffers", err);
		BeginCommandBuffer = (VkFn.BeginCommandBuffer)gdpa(device, "vkBeginCommandBuffer"); ok &= Need((void*)BeginCommandBuffer, "vkBeginCommandBuffer", err);
		EndCommandBuffer = (VkFn.EndCommandBuffer)gdpa(device, "vkEndCommandBuffer"); ok &= Need((void*)EndCommandBuffer, "vkEndCommandBuffer", err);
		ResetCommandBuffer = (VkFn.ResetCommandBuffer)gdpa(device, "vkResetCommandBuffer"); ok &= Need((void*)ResetCommandBuffer, "vkResetCommandBuffer", err);
		CmdBindPipeline = (VkFn.CmdBindPipeline)gdpa(device, "vkCmdBindPipeline"); ok &= Need((void*)CmdBindPipeline, "vkCmdBindPipeline", err);
		CmdBindDescriptorSets = (VkFn.CmdBindDescriptorSets)gdpa(device, "vkCmdBindDescriptorSets"); ok &= Need((void*)CmdBindDescriptorSets, "vkCmdBindDescriptorSets", err);
		CmdPushConstants = (VkFn.CmdPushConstants)gdpa(device, "vkCmdPushConstants"); ok &= Need((void*)CmdPushConstants, "vkCmdPushConstants", err);
		CmdDispatch = (VkFn.CmdDispatch)gdpa(device, "vkCmdDispatch"); ok &= Need((void*)CmdDispatch, "vkCmdDispatch", err);
		CmdCopyBuffer = (VkFn.CmdCopyBuffer)gdpa(device, "vkCmdCopyBuffer"); ok &= Need((void*)CmdCopyBuffer, "vkCmdCopyBuffer", err);
		CmdFillBuffer = (VkFn.CmdFillBuffer)gdpa(device, "vkCmdFillBuffer"); ok &= Need((void*)CmdFillBuffer, "vkCmdFillBuffer", err);
		CmdPipelineBarrier = (VkFn.CmdPipelineBarrier)gdpa(device, "vkCmdPipelineBarrier"); ok &= Need((void*)CmdPipelineBarrier, "vkCmdPipelineBarrier", err);
		CmdResetQueryPool = (VkFn.CmdResetQueryPool)gdpa(device, "vkCmdResetQueryPool"); ok &= Need((void*)CmdResetQueryPool, "vkCmdResetQueryPool", err);
		CmdWriteTimestamp = (VkFn.CmdWriteTimestamp)gdpa(device, "vkCmdWriteTimestamp"); ok &= Need((void*)CmdWriteTimestamp, "vkCmdWriteTimestamp", err);
		return ok;
	}
}
