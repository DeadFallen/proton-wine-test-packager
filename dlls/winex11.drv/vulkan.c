/* X11DRV Vulkan implementation
 *
 * Copyright 2017 Roderick Colenbrander
 *
 * This library is free software; you can redistribute it and/or
 * modify it under the terms of the GNU Lesser General Public
 * License as published by the Free Software Foundation; either
 * version 2.1 of the License, or (at your option) any later version.
 *
 * This library is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
 * Lesser General Public License for more details.
 *
 * You should have received a copy of the GNU Lesser General Public
 * License along with this library; if not, write to the Free Software
 * Foundation, Inc., 51 Franklin St, Fifth Floor, Boston, MA 02110-1301, USA
 */

/* NOTE: If making changes here, consider whether they should be reflected in
 * the other drivers. */

#if 0
#pragma makedep unix
#endif

#include "config.h"

#include <stdarg.h>
#include <stdio.h>
#include <stdint.h>
#include <dlfcn.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>

#include "ntstatus.h"
#define WIN32_NO_STATUS
#include "windef.h"
#include "winbase.h"

#include "wine/debug.h"
#include "x11drv.h"
#include "xcomposite.h"

#define WINE_VULKAN_NO_X11_TYPES
#include "wine/vulkan.h"
#include "wine/vulkan_driver.h"

WINE_DEFAULT_DEBUG_CHANNEL(vulkan);

struct ANativeWindow;
#define ANDROID_VK_STRUCTURE_TYPE_ANDROID_SURFACE_CREATE_INFO_KHR ((VkStructureType)1000008000)

struct android_vk_surface_create_info
{
    VkStructureType sType;
    const void *pNext;
    VkFlags flags;
    struct ANativeWindow *window;
};

typedef VkResult (*android_vk_create_surface_khr)( VkInstance instance,
        const struct android_vk_surface_create_info *create_info,
        const VkAllocationCallbacks *allocator, VkSurfaceKHR *surface );
typedef struct ANativeWindow *(*direct_present_acquire_vulkan_func)(uint64_t hwnd, uint32_t x11_window,
                                                                     uint32_t x11_whole_window, uint64_t owner);
typedef void (*direct_present_release_func)(struct ANativeWindow *window);
typedef void (*direct_present_forget_vulkan_func)(uint64_t hwnd, uint64_t owner);

static const struct vulkan_driver_funcs x11drv_vulkan_driver_funcs;
static void *android_vulkan_handle;
static void *android_direct_present_bridge;
static direct_present_acquire_vulkan_func direct_present_acquire_vulkan;
static direct_present_release_func direct_present_release;
static direct_present_forget_vulkan_func direct_present_forget_vulkan;
static pthread_once_t android_surface_once = PTHREAD_ONCE_INIT;

static BOOL android_direct_present(void)
{
    const char *value = getenv( "WINE_ANDROID_DIRECT_PRESENT" );
    return value && !strcmp( value, "1" );
}

static void android_load_direct_present_bridge(void)
{
    const char *path = getenv( "WINE_ANDROID_DIRECT_PRESENT_LIB" );
    if (!path || !*path)
    {
        ERR( "WINE_ANDROID_DIRECT_PRESENT_LIB is not set\n" );
        return;
    }
    if (!(android_direct_present_bridge = dlopen( path, RTLD_NOW | RTLD_LOCAL )))
    {
        ERR( "Failed to load Android direct-present bridge %s: %s\n", debugstr_a(path), dlerror() );
        return;
    }
    direct_present_acquire_vulkan = (direct_present_acquire_vulkan_func)dlsym(
            android_direct_present_bridge, "android_direct_present_acquire_vulkan" );
    direct_present_release = (direct_present_release_func)dlsym(
            android_direct_present_bridge, "android_direct_present_release" );
    direct_present_forget_vulkan = (direct_present_forget_vulkan_func)dlsym(
            android_direct_present_bridge, "android_direct_present_forget_vulkan" );
    if (!direct_present_acquire_vulkan || !direct_present_release || !direct_present_forget_vulkan)
    {
        ERR( "Android direct-present bridge is missing required exports\n" );
        direct_present_acquire_vulkan = NULL;
        direct_present_release = NULL;
        direct_present_forget_vulkan = NULL;
    }
}

static struct ANativeWindow *android_acquire_surface( uint64_t hwnd, uint32_t x11_window,
                                                       uint32_t whole_window, uint64_t owner )
{
    return direct_present_acquire_vulkan ?
           direct_present_acquire_vulkan( hwnd, x11_window, whole_window, owner ) : NULL;
}

static void android_forget_surface( uint64_t hwnd, uint64_t owner )
{
    if (direct_present_forget_vulkan) direct_present_forget_vulkan( hwnd, owner );
}

static VkResult X11DRV_vulkan_surface_create( HWND hwnd, BOOL raw, const struct vulkan_instance *instance,
                                              VkSurfaceKHR *handle, struct client_surface **client )
{
    VkXlibSurfaceCreateInfoKHR info =
    {
        .sType = VK_STRUCTURE_TYPE_XLIB_SURFACE_CREATE_INFO_KHR,
        .dpy = gdi_display,
    };

    TRACE( "%p %p %p %p\n", hwnd, instance, handle, client );

    if (!(info.window = x11drv_client_surface_create( hwnd, raw, 0, client ))) return VK_ERROR_OUT_OF_HOST_MEMORY;

    if (android_direct_present())
    {
        PFN_vkGetInstanceProcAddr get_instance_proc_addr;
        android_vk_create_surface_khr create_android_surface;
        struct ANativeWindow *window;
        Window whole_window;
        struct android_vk_surface_create_info android_info =
        {
            .sType = ANDROID_VK_STRUCTURE_TYPE_ANDROID_SURFACE_CREATE_INFO_KHR,
        };
        VkResult result;
        const uint64_t owner = (uint64_t)(uintptr_t)instance->host.instance;

        pthread_once( &android_surface_once, android_load_direct_present_bridge );
        if (!direct_present_acquire_vulkan || !direct_present_release || !direct_present_forget_vulkan)
        {
            client_surface_release( *client );
            *client = NULL;
            return VK_ERROR_SURFACE_LOST_KHR;
        }
        if (!android_vulkan_handle ||
            !(get_instance_proc_addr = (PFN_vkGetInstanceProcAddr)dlsym( android_vulkan_handle, "vkGetInstanceProcAddr" )) ||
            !(create_android_surface = (android_vk_create_surface_khr)get_instance_proc_addr(
                    instance->host.instance, "vkCreateAndroidSurfaceKHR" )))
        {
            ERR( "Host Vulkan does not expose vkCreateAndroidSurfaceKHR\n" );
            client_surface_release( *client );
            *client = NULL;
            return VK_ERROR_EXTENSION_NOT_PRESENT;
        }
        whole_window = X11DRV_get_whole_window( NtUserGetAncestor( hwnd, GA_ROOT ) );
        if (!(window = android_acquire_surface( (uint64_t)(uintptr_t)hwnd,
                                                      (uint32_t)info.window, (uint32_t)whole_window,
                                                      owner )))
        {
            android_forget_surface( (uint64_t)(uintptr_t)hwnd, owner );
            client_surface_release( *client );
            *client = NULL;
            return VK_ERROR_SURFACE_LOST_KHR;
        }

        android_info.window = window;
        result = create_android_surface( instance->host.instance, &android_info, NULL, handle );
        direct_present_release( window );
        if (result != VK_SUCCESS)
        {
            ERR( "Failed to create Android Vulkan surface for owner=0x%s, result %d\n",
                 wine_dbgstr_longlong( owner ), result );
            android_forget_surface( (uint64_t)(uintptr_t)hwnd, owner );
            client_surface_release( *client );
            *client = NULL;
            return result;
        }
        TRACE( "Created Android surface 0x%s, client %s\n", wine_dbgstr_longlong( *handle ),
               debugstr_client_surface( *client ) );
        return VK_SUCCESS;
    }

    if (instance->p_vkCreateXlibSurfaceKHR( instance->host.instance, &info, NULL /* allocator */, handle ))
    {
        ERR("Failed to create Xlib surface\n");
        client_surface_release( *client );
        return VK_ERROR_OUT_OF_HOST_MEMORY;
    }

    TRACE( "Created surface 0x%s, client %s\n", wine_dbgstr_longlong( *handle ), debugstr_client_surface( *client ) );
    return VK_SUCCESS;
}

static VkColorSpaceKHR X11DRV_vulkan_map_colorspace( VkColorSpaceKHR colorspace, struct client_surface *client )
{
    return colorspace;
}

static void X11DRV_vulkan_surface_set_alpha( VkCompositeAlphaFlagBitsKHR alpha_bits,
                                             struct client_surface *client )
{
}

static VkBool32 X11DRV_get_physical_device_presentation_support( struct vulkan_physical_device *physical_device, uint32_t index )
{
    struct vulkan_instance *instance = physical_device->instance;
    TRACE( "%p %u\n", physical_device, index );
    if (android_direct_present()) return VK_TRUE;
    return instance->p_vkGetPhysicalDeviceXlibPresentationSupportKHR( physical_device->host.physical_device, index, gdi_display,
                                                                      default_visual.visual->visualid );
}

static void X11DRV_map_instance_extensions( struct vulkan_instance_extensions *extensions )
{
    /* Android surfaces do not use the Xlib surface extension. */
    if (android_direct_present()) return;
    if (extensions->has_VK_KHR_win32_surface) extensions->has_VK_KHR_xlib_surface = 1;
    if (extensions->has_VK_KHR_xlib_surface) extensions->has_VK_KHR_win32_surface = 1;
}

static void X11DRV_map_device_extensions( struct vulkan_device_extensions *extensions )
{
    if (extensions->has_VK_KHR_external_memory_win32) extensions->has_VK_KHR_external_memory_fd = 1;
    if (extensions->has_VK_KHR_external_memory_fd) extensions->has_VK_KHR_external_memory_win32 = 1;
    if (extensions->has_VK_KHR_external_semaphore_win32) extensions->has_VK_KHR_external_semaphore_fd = 1;
    if (extensions->has_VK_KHR_external_semaphore_fd) extensions->has_VK_KHR_external_semaphore_win32 = 1;
    if (extensions->has_VK_KHR_external_fence_win32) extensions->has_VK_KHR_external_fence_fd = 1;
    if (extensions->has_VK_KHR_external_fence_fd) extensions->has_VK_KHR_external_fence_win32 = 1;
    extensions->has_VK_WINE_openvr_device_extensions = 1;
    extensions->has_VK_WINE_openxr_device_extensions = 1;
}

static const struct vulkan_driver_funcs x11drv_vulkan_driver_funcs =
{
    .p_vulkan_surface_create = X11DRV_vulkan_surface_create,
    .p_vulkan_map_colorspace = X11DRV_vulkan_map_colorspace,
    .p_vulkan_surface_set_alpha = X11DRV_vulkan_surface_set_alpha,
    .p_get_physical_device_presentation_support = X11DRV_get_physical_device_presentation_support,
    .p_map_instance_extensions = X11DRV_map_instance_extensions,
    .p_map_device_extensions = X11DRV_map_device_extensions,
};

UINT X11DRV_VulkanInit( UINT version, void *vulkan_handle, const struct vulkan_driver_funcs **driver_funcs )
{
    if (version != WINE_VULKAN_DRIVER_VERSION)
    {
        ERR( "version mismatch, win32u wants %u but driver has %u\n", version, WINE_VULKAN_DRIVER_VERSION );
        return STATUS_INVALID_PARAMETER;
    }

    android_vulkan_handle = vulkan_handle;
    *driver_funcs = &x11drv_vulkan_driver_funcs;
    return STATUS_SUCCESS;
}
