if(ANDROID OR HarmonyOS)
    set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY BOTH)
    set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE BOTH)
    set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE BOTH)
endif()

find_program(PROTOBUF_PROTOC_EXECUTABLE
                NAMES protoc
                PATHS ${MTM_DEPS_DIR}/tools)

find_program(GRPC_CPP_PLUGIN_EXECUTABLE
                NAMES grpc_cpp_plugin
                PATHS ${MTM_DEPS_DIR}/tools)
# message(STATUS "PROTOBUF_PROTOC_EXECUTABLE:${PROTOBUF_PROTOC_EXECUTABLE}, GRPC_CPP_PLUGIN_EXECUTABLE:${GRPC_CPP_PLUGIN_EXECUTABLE}")

find_package(LibYUV REQUIRED)

### Android stduio jplayer debug


#find_package(LibFFMPEG REQUIRED) //

#find_package(LibOpenSSL REQUIRED) //

if (NOT HarmonyOS)
    find_package(LibMbedTLS REQUIRED)
endif()

if(WINDOWS OR MACOSX)
    find_package(LibGLFW REQUIRED)
endif()

#find_package(LibABSL REQUIRED)
#find_package(LibProtobuf REQUIRED)
#find_package(LibGRPC REQUIRED)

#find_package(LIBFFTW3 REQUIRED)
#find_package(LIBSamplerate REQUIRED)

# find_package(LibVULKAN REQUIRED)
if(WINDOWS)
    # find_package(LibCUDA REQUIRED)
    find_package(LibBreakpad REQUIRED)
    find_package(LIBZLIB REQUIRED)
    # find_package(LIBJPUBLISHER REQUIRED)
#    find_package(LIBTRANSCORE REQUIRED)
endif()

#find_package(LIBFDKAAC REQUIRED)

#find_package(LIBSOUNDTOUCH REQUIRED)

#find_package(LIBJSONC REQUIRED)
#find_package(LIBMP4V2 REQUIRED)

if (NOT HarmonyOS)
find_package(LIBBUNGEE REQUIRED)
find_package(LIBRUBBERBAND REQUIRED)
endif()


if(IOS)
find_package(LIBVPX REQUIRED)
find_package(LIBSPDLOG REQUIRED)
endif()

if(ANDROID OR HarmonyOS)
#    find_package(LibFFMPEG_AOS REQUIRED)
#    find_package(LIBZLIB REQUIRED)
else()
#    find_package(LibFFMPEGMediaCloud REQUIRED)  #  CMAKE_FIND_PACKAGE_NAME = LibFFMPEGMediaCloud
endif()

#**********************************************************************************#
# set(ENABLE_CUDA FALSE)
if (ENABLE_CUDA) #WINDOWS OR LINUX
    add_definitions(-DHAVE_CUDA)
    if (WINDOWS)
        set(USER_CUDA_INCLUDE_DIR "C:/Program Files/NVIDIA GPU Computing Toolkit/CUDA/v11.7/include")
        set(USER_CUDA_LIB_DIR "C:/Program Files/NVIDIA GPU Computing Toolkit/CUDA/v11.7/lib/x64")

        message(STATUS "A USER_CUDA_INCLUDE_DIR is: ${USER_CUDA_INCLUDE_DIR} ")
        message(STATUS "A USER_CUDA_LIB_DIR ${USER_CUDA_LIB_DIR} ")
    elseif (LINUX)
        set(USER_CUDA_INCLUDE_DIR "/usr/local/cuda/include")
        set(USER_CUDA_LIB_DIR "/usr/local/cuda/lib64")

        message(STATUS "A USER_CUDA_INCLUDE_DIR is: ${USER_CUDA_INCLUDE_DIR} ")
        message(STATUS "A USER_CUDA_LIB_DIR ${USER_CUDA_LIB_DIR} ")
    endif()
endif()

#**********************************************************************************#
if(ENABLE_VULKAN)
    add_definitions(-DHAVE_VULKAN)
    if(WINDOWS)
        set(USER_VULKAN_INCLUDE_DIR "C:/VulkanSDK/1.3.239.0/Include")
        set(USER_VULKAN_LIB_DIR "C:/VulkanSDK/1.3.239.0/lib")
    elseif(LINUX)
        set(USER_VULKAN_INCLUDE_DIR "/usr/local/vulkan/include")
        set(USER_VULKAN_LIB_DIR "/usr/local/vulkan/lib")
    endif(WINDOWS)
    message(STATUS "A USER_VULKAN_INCLUDE_DIR is: ${USER_VULKAN_INCLUDE_DIR} ")
    message(STATUS "A USER_VULKAN_LIB_DIR ${USER_VULKAN_LIB_DIR} ")
endif()

#**********************************************************************************#