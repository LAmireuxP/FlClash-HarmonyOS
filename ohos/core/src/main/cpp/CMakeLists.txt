cmake_minimum_required(VERSION 3.22.1)

project("core")

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)

if (NOT "${OHOS_ARCH}" STREQUAL "")
    set(CORE_ABI "${OHOS_ARCH}")
else ()
    set(CORE_ABI "arm64-v8a")
endif ()

if (NOT "${CMAKE_BUILD_TYPE}" STREQUAL "Debug")
    set(CMAKE_BUILD_TYPE Release CACHE STRING "Build type" FORCE)
    add_compile_options(-O3 -flto -fno-exceptions -fno-rtti)
    add_link_options(-flto -Wl,--gc-sections)
endif ()

set(CONCORD_LIB_DIR "${CMAKE_SOURCE_DIR}/../../../libs/${CORE_ABI}")
link_directories(${CONCORD_LIB_DIR})

add_library(${CMAKE_PROJECT_NAME} SHARED core.cpp)
target_link_libraries(${CMAKE_PROJECT_NAME}
        libace_napi.z.so
        concord)
