set(DEP_TARGET Opus::opus)
set(DEP_LIBS opus)
set(DEP_INCLUDE_SUBDIRS opus)
set(DEP_SYSTEM_HEADER opus/opus.h)

if(DEP_STATIC)
    list(APPEND DEP_CMAKE_ARGS
        -DBUILD_SHARED_LIBS=OFF
        -DCMAKE_POSITION_INDEPENDENT_CODE=ON
    )
endif()

# Supported on wasm (built by build_platform.cmake for OS=wasm)
set(DEP_WASM ON)
