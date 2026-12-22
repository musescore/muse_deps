# Builds a single dependency

# Release download root
# Resolution order (first wins):
#   1. -DEXTDEPS_PREBUILT_URL=<url>       explicit per-run override
#   2. $EXTDEPS_PREBUILT_URL              environment
#   3. prebuilt_url.txt at the repo root
#   4. hard-coded default
if(NOT DEFINED EXTDEPS_PREBUILT_URL AND DEFINED ENV{EXTDEPS_PREBUILT_URL})
    set(EXTDEPS_PREBUILT_URL "$ENV{EXTDEPS_PREBUILT_URL}")
endif()
if(NOT EXTDEPS_PREBUILT_URL AND EXISTS "${CMAKE_CURRENT_LIST_DIR}/../prebuilt_url.txt")
    file(READ "${CMAKE_CURRENT_LIST_DIR}/../prebuilt_url.txt" EXTDEPS_PREBUILT_URL)
    string(STRIP "${EXTDEPS_PREBUILT_URL}" EXTDEPS_PREBUILT_URL)
endif()
if(NOT EXTDEPS_PREBUILT_URL)
    set(EXTDEPS_PREBUILT_URL "https://github.com/musescore/muse_deps/releases/download")
endif()

get_filename_component(_BD_REPO_ROOT "${CMAKE_CURRENT_LIST_DIR}" DIRECTORY)

# Source download cache location. order same as above. (todo: find a better place on Windows)
function(_bd_resolve_cache out)
    if(DEFINED ENV{EXTDEPS_CACHE})
        set(${out} "$ENV{EXTDEPS_CACHE}" PARENT_SCOPE)
    elseif(DEFINED ENV{XDG_CACHE_HOME})
        set(${out} "$ENV{XDG_CACHE_HOME}/extdeps" PARENT_SCOPE)
    else()
        set(${out} "$ENV{HOME}/.cache/extdeps" PARENT_SCOPE)
    endif()
endfunction()

# Get the archive extension from a basename
function(_bd_src_ext basename out)
    if(basename MATCHES "\\.(tar\\.gz|tar\\.xz|tar\\.bz2|tgz|zip)$")
        set(${out} "${CMAKE_MATCH_1}" PARENT_SCOPE)
    else()
        get_filename_component(_ext "${basename}" LAST_EXT)
        string(REGEX REPLACE "^\\." "" _ext "${_ext}")
        set(${out} "${_ext}" PARENT_SCOPE)
    endif()
endfunction()

# Return the source mirror URL, read from env or prebuilt.lock
function(_bd_mirror repo_root out)
    if(DEFINED ENV{EXTDEPS_MIRROR})
        set(${out} "$ENV{EXTDEPS_MIRROR}" PARENT_SCOPE)
        return()
    endif()
    set(${out} "" PARENT_SCOPE)
    set(lock_file "${repo_root}/prebuilt.lock")
    if(NOT EXISTS "${lock_file}")
        return()
    endif()
    file(STRINGS "${lock_file}" first_line LIMIT_COUNT 1)
    if(NOT first_line)
        return()
    endif()
    string(REGEX MATCH "[^ ]+$" release_tag "${first_line}")
    set(_base "${EXTDEPS_PREBUILT_URL}")
    if(EXISTS "${repo_root}/prebuilt_url.txt")
        file(READ "${repo_root}/prebuilt_url.txt" _base)
        string(STRIP "${_base}" _base)
    endif()
    set(${out} "${_base}/${release_tag}" PARENT_SCOPE)
endfunction()

# Split a DEP_SOURCES entry "sub|kind|location|pin" into its four fields.
macro(_bd_parse_source entry out_sub out_kind out_loc out_pin)
    string(REPLACE "|" ";" _bd_sf "${entry}")
    list(GET _bd_sf 0 ${out_sub})
    list(GET _bd_sf 1 ${out_kind})
    list(GET _bd_sf 2 ${out_loc})
    list(GET _bd_sf 3 ${out_pin})
endmacro()

# Try each URL in turn (retrying, verifying sha256).
# Sets out_ok TRUE on the first good download
function(_bd_try_fetch dest sha256 out_ok)
    set(${out_ok} FALSE PARENT_SCOPE)
    foreach(url ${ARGN})
        foreach(attempt 1 2 3)
            file(DOWNLOAD "${url}" "${dest}" STATUS _status INACTIVITY_TIMEOUT 30)
            list(GET _status 0 _code)
            if(_code EQUAL 0)
                file(SHA256 "${dest}" _got_sha256)
                if(_got_sha256 STREQUAL "${sha256}")
                    set(${out_ok} TRUE PARENT_SCOPE)
                    return()
                endif()
                message(WARNING "[fetch] ${url}: sha256 ${_got_sha256} != ${sha256}")
            else()
                message(STATUS "[fetch] attempt ${attempt} failed: ${url} (${_status})")
            endif()
            file(REMOVE "${dest}")
        endforeach()
    endforeach()
endfunction()

# Download from the first working URL or fail hard.
function(_bd_fetch dest sha256)
    _bd_try_fetch("${dest}" "${sha256}" _ok ${ARGN})
    if(NOT _ok)
        message(FATAL_ERROR "[fetch] all sources failed for ${dest}")
    endif()
endfunction()

# Run a command with reporting
function(_bd_run)
    execute_process(COMMAND ${ARGN} RESULT_VARIABLE _result)
    if(NOT _result EQUAL 0)
        message(FATAL_ERROR "Command failed (${_result}): ${ARGN}")
    endif()
endfunction()

# Run a command in a working directory with reporting
function(_bd_run_dir wd)
    execute_process(COMMAND ${ARGN} WORKING_DIRECTORY "${wd}" RESULT_VARIABLE _result)
    if(NOT _result EQUAL 0)
        message(FATAL_ERROR "Command failed (${_result}) in ${wd}: ${ARGN}")
    endif()
endfunction()

# Find the Emscripten toolchain file: from the emcc compiler location or from $EMSDK
function(_bd_emscripten_toolchain out)
    set(_candidates "")
    if(CMAKE_C_COMPILER)
        get_filename_component(_emcc_dir "${CMAKE_C_COMPILER}" DIRECTORY)
        list(APPEND _candidates "${_emcc_dir}/cmake/Modules/Platform/Emscripten.cmake")
    endif()
    if(DEFINED ENV{EMSDK})
        list(APPEND _candidates "$ENV{EMSDK}/upstream/emscripten/cmake/Modules/Platform/Emscripten.cmake")
    endif()
    foreach(_candidate ${_candidates})
        if(EXISTS "${_candidate}")
            set(${out} "${_candidate}" PARENT_SCOPE)
            return()
        endif()
    endforeach()
    message(FATAL_ERROR "Emscripten toolchain file not found (tried: ${_candidates})")
endfunction()

# Configure, build, and install a standard CMake project.
function(_bd_cmake_build srcdir)
    string(REPLACE "@RECIPE_DIR@" "${BD_RECIPE_DIR}" _dep_cmake_args "${DEP_CMAKE_ARGS}")

    set(_bd_generator "${CMAKE_GENERATOR}")
    if(NOT _bd_generator)
        set(_bd_generator Ninja)
    endif()

    set(_configure_args -S "${srcdir}" -B "${BUILD}" -G "${_bd_generator}"
            -DCMAKE_BUILD_TYPE=${BD_CONFIG}
            -DCMAKE_INSTALL_PREFIX=${INSTALL}
            -DCMAKE_POLICY_VERSION_MINIMUM=3.5
            ${_dep_cmake_args})

    if(BD_OS STREQUAL "wasm")
        # Cross-compile with the plain Emscripten toolchain (the app may use a wrapper, e.g. Qt's one)
        _bd_emscripten_toolchain(_emscripten_toolchain)
        list(APPEND _configure_args
            -DCMAKE_TOOLCHAIN_FILE=${_emscripten_toolchain}
            -DBUILD_SHARED_LIBS=OFF)
    elseif(BD_OS STREQUAL "ios")
        # Cross-compile with the app's own iOS toolchain. Forward both the plain CMake
        # Apple vars and PLATFORM/ARCHS/DEPLOYMENT_TARGET, since some wrappers (e.g.
        # leetal/ios-cmake) read the latter and override the former with their own defaults.
        if(NOT CMAKE_TOOLCHAIN_FILE)
            message(FATAL_ERROR "[${BD_NAME}] OS=ios requires the outer configure to set CMAKE_TOOLCHAIN_FILE (an iOS toolchain)")
        endif()
        list(APPEND _configure_args
            -DCMAKE_TOOLCHAIN_FILE=${CMAKE_TOOLCHAIN_FILE}
            -DCMAKE_SYSTEM_NAME=${CMAKE_SYSTEM_NAME}
            -DCMAKE_OSX_SYSROOT=${CMAKE_OSX_SYSROOT}
            -DCMAKE_OSX_ARCHITECTURES=${CMAKE_OSX_ARCHITECTURES}
            -DCMAKE_OSX_DEPLOYMENT_TARGET=${CMAKE_OSX_DEPLOYMENT_TARGET}
            -DPLATFORM=${PLATFORM}
            -DARCHS=${ARCHS}
            -DDEPLOYMENT_TARGET=${DEPLOYMENT_TARGET})
    elseif(BD_OS STREQUAL "android")
        # Cross-compile with the Android NDK's own toolchain file, forwarding the
        # same ABI/platform level the outer (Gradle-driven) configure was set up with.
        if(NOT CMAKE_TOOLCHAIN_FILE)
            message(FATAL_ERROR "[${BD_NAME}] OS=android requires the outer configure to set CMAKE_TOOLCHAIN_FILE (the NDK's android.toolchain.cmake)")
        endif()
        list(APPEND _configure_args
            -DCMAKE_TOOLCHAIN_FILE=${CMAKE_TOOLCHAIN_FILE}
            -DANDROID_ABI=${ANDROID_ABI}
            -DANDROID_PLATFORM=${ANDROID_PLATFORM}
            -DBUILD_SHARED_LIBS=OFF)
    else()
        if(CMAKE_C_COMPILER)
            list(APPEND _configure_args -DCMAKE_C_COMPILER=${CMAKE_C_COMPILER})
        endif()
        if(CMAKE_CXX_COMPILER)
            list(APPEND _configure_args -DCMAKE_CXX_COMPILER=${CMAKE_CXX_COMPILER})
        endif()
    endif()

    # Prepare initial cache variables
    set(_initial_cache "")
    if(BD_DEPENDS_PREFIXES)
        string(APPEND _initial_cache "set(CMAKE_PREFIX_PATH \"${BD_DEPENDS_PREFIXES}\" CACHE STRING \"\" FORCE)\n")
    endif()

    # The Emscripten and Android NDK toolchains search only inside the find root paths
    # (CMAKE_FIND_ROOT_PATH_MODE_* ONLY by default), so the dependency prefixes must be
    # find roots too, or a recipe's own find_package() calls won't see them.
    if((BD_OS STREQUAL "wasm" OR BD_OS STREQUAL "android") AND BD_DEPENDS_PREFIXES)
        string(APPEND _initial_cache "set(CMAKE_FIND_ROOT_PATH \"${BD_DEPENDS_PREFIXES}\" CACHE STRING \"\" FORCE)\n")
    endif()

    if(BD_OS STREQUAL "macos")
        if(BD_ARCH STREQUAL "universal")
            set(_osx_archs "x86_64;arm64")
        elseif(BD_ARCH STREQUAL "aarch64")
            set(_osx_archs "arm64")
        else()
            set(_osx_archs "x86_64")
        endif()
        string(APPEND _initial_cache "set(CMAKE_OSX_ARCHITECTURES \"${_osx_archs}\" CACHE STRING \"\" FORCE)\n")
        string(APPEND _initial_cache "set(CMAKE_OSX_DEPLOYMENT_TARGET \"${DEP_MACOS_DEPLOYMENT_TARGET}\" CACHE STRING \"\" FORCE)\n")
    endif()

    if(_initial_cache)
        file(MAKE_DIRECTORY "${BUILD}")
        file(WRITE "${BUILD}/init.cmake" "${_initial_cache}")
        list(APPEND _configure_args -C "${BUILD}/init.cmake")
    endif()

    # Run configure and build
    _bd_run(${CMAKE_COMMAND} ${_configure_args})
    _bd_run(${CMAKE_COMMAND} --build "${BUILD}" --config ${BD_CONFIG} --target install --parallel)
endfunction()

# Linux: ensure installed shared libs have their SONAME symlinks.
function(_bd_ensure_sonames os name install_dir)
    if(NOT os STREQUAL "linux")
        return()
    endif()
    find_program(READELF NAMES readelf)
    file(GLOB _shared_libs "${install_dir}/lib/*.so.*")
    foreach(_shared_lib ${_shared_libs})
        if(IS_SYMLINK "${_shared_lib}")
            continue()
        endif()
        get_filename_component(_lib_dir "${_shared_lib}" DIRECTORY)
        get_filename_component(_lib_name "${_shared_lib}" NAME)
        set(_wanted "")
        if(_lib_name MATCHES "^(.+\\.so\\.[0-9]+)\\.")
            list(APPEND _wanted "${CMAKE_MATCH_1}")
        endif()
        if(READELF)
            execute_process(COMMAND ${READELF} -d "${_shared_lib}"
                            OUTPUT_VARIABLE _dynamic_section ERROR_QUIET RESULT_VARIABLE _result)
            if(_result EQUAL 0 AND _dynamic_section MATCHES "\\(SONAME\\)[^\n]*\\[([^]]+)\\]")
                list(APPEND _wanted "${CMAKE_MATCH_1}")
            endif()
        endif()
        if(_wanted)
            list(REMOVE_DUPLICATES _wanted)
        endif()
        foreach(_soname ${_wanted})
            if(NOT _soname STREQUAL _lib_name AND NOT EXISTS "${_lib_dir}/${_soname}")
                file(CREATE_LINK "${_lib_name}" "${_lib_dir}/${_soname}" SYMBOLIC)
                message(STATUS "[${name}] soname symlink ${_soname} -> ${_lib_name}")
            endif()
        endforeach()
    endforeach()
endfunction()

# Patch RPATH so a dep point to its sibling libraries
function(_bd_relocatable_elf os name install_dir depends_prefixes)
    if(os STREQUAL "windows" OR os STREQUAL "macos" OR os STREQUAL "wasm" OR os STREQUAL "ios")
        return()
    endif()

    # A STATIC build only consumes the .a; skip fixing up any .so the recipe's
    # own CMakeLists built alongside it regardless of BUILD_SHARED_LIBS.
    if(DEP_STATIC)
        return()
    endif()

    if(NOT EXISTS "${install_dir}/lib")
        return()
    endif()

    file(GLOB _shared_libs "${install_dir}/lib/*.so" "${install_dir}/lib/*.so.*")
    if(NOT _shared_libs)
        return()
    endif()

    find_program(PATCHELF NAMES patchelf)
    if(NOT PATCHELF)
        message(FATAL_ERROR "[${name}] patchelf not found")
    endif()

    get_filename_component(_install_lib "${install_dir}/lib" ABSOLUTE)
    set(_rpath_entries "\$ORIGIN")
    foreach(_prefix ${depends_prefixes})
        if(EXISTS "${_prefix}/lib")
            get_filename_component(_dep_lib "${_prefix}/lib" ABSOLUTE)
            file(RELATIVE_PATH _rel "${_install_lib}" "${_dep_lib}")
            list(APPEND _rpath_entries "\$ORIGIN/${_rel}")
        endif()
    endforeach()

    list(REMOVE_DUPLICATES _rpath_entries)
    list(JOIN _rpath_entries ":" _rpath)

    foreach(_shared_lib ${_shared_libs})
        if(IS_SYMLINK "${_shared_lib}")
            continue()
        endif()

        execute_process(COMMAND "${PATCHELF}" --print-rpath "${_shared_lib}"
                        OUTPUT_VARIABLE _current_rpath OUTPUT_STRIP_TRAILING_WHITESPACE
                        ERROR_QUIET RESULT_VARIABLE _result)
        if(NOT _result EQUAL 0)
            continue()
        endif()
        if(_current_rpath STREQUAL _rpath)
            continue()
        endif()

        execute_process(COMMAND "${PATCHELF}" --set-rpath "${_rpath}" "${_shared_lib}"
                        RESULT_VARIABLE _result)
        if(NOT _result EQUAL 0)
            message(FATAL_ERROR "[${name}] patchelf failed for ${_shared_lib}")
        endif()
    endforeach()
endfunction()

# macOS: make installed dylibs relocatable, and point them at sibling deps'
# lib directories so transitive runtime dependencies can be found.
function(_bd_relocatable_macos os name install_dir depends_prefixes)
    if(NOT os STREQUAL "macos")
        return()
    endif()
    find_program(INSTALL_NAME_TOOL NAMES install_name_tool)
    find_program(OTOOL NAMES otool)
    if(NOT INSTALL_NAME_TOOL OR NOT OTOOL)
        return()
    endif()

    file(GLOB _dylibs "${install_dir}/lib/*.dylib")
    if(NOT _dylibs)
        return()
    endif()

    get_filename_component(_install_lib "${install_dir}/lib" ABSOLUTE)
    set(_rpath_entries "@loader_path")
    foreach(_prefix ${depends_prefixes})
        if(EXISTS "${_prefix}/lib")
            get_filename_component(_dep_lib "${_prefix}/lib" ABSOLUTE)
            file(RELATIVE_PATH _rel "${_install_lib}" "${_dep_lib}")
            list(APPEND _rpath_entries "@loader_path/${_rel}")
        endif()
    endforeach()
    list(REMOVE_DUPLICATES _rpath_entries)

    foreach(_dylib ${_dylibs})
        if(IS_SYMLINK "${_dylib}")
            continue()
        endif()
        execute_process(COMMAND ${OTOOL} -D "${_dylib}" OUTPUT_VARIABLE _install_name ERROR_QUIET)
        get_filename_component(_name "${_dylib}" NAME)
        if(NOT _install_name MATCHES "@rpath/")
            execute_process(COMMAND ${INSTALL_NAME_TOOL} -id "@rpath/${_name}" "${_dylib}" ERROR_QUIET)
            message(STATUS "[${name}] install_name -> @rpath/${_name}")
        endif()

        foreach(_entry ${_rpath_entries})
            execute_process(COMMAND ${INSTALL_NAME_TOOL} -add_rpath "${_entry}" "${_dylib}"
                            RESULT_VARIABLE _result ERROR_VARIABLE _err)
            # duplicate entries are expected when re-running
            if(NOT _result EQUAL 0 AND NOT _err MATCHES "duplicate")
                message(FATAL_ERROR "[${name}] add_rpath ${_entry} failed for ${_dylib}: ${_err}")
            endif()
        endforeach()
    endforeach()
endfunction()

# Fix up libraries
function(_bd_fixup_installed os name install_dir depends_prefixes)
    _bd_ensure_sonames("${os}" "${name}" "${install_dir}")
    _bd_relocatable_elf("${os}" "${name}" "${install_dir}" "${depends_prefixes}")
    _bd_relocatable_macos("${os}" "${name}" "${install_dir}" "${depends_prefixes}")
endfunction()

# Tools are consumed from <prefix>/bin (see extdeps_resolve), so a tool recipe
# must install its executables there on every platform
function(_bd_check_tool_layout recipe_dir name install_dir)
    # Function scope: the recipe's DEP_* variables don't leak to the caller
    include("${recipe_dir}/meta.cmake")
    if(DEP_KIND STREQUAL "tool" AND NOT IS_DIRECTORY "${install_dir}/bin")
        message(FATAL_ERROR "[${name}] tool installed without bin/ in ${install_dir}; "
                            "fix the recipe so the executables go to <prefix>/bin")
    endif()
endfunction()

# Create a signature of the recipe directory and its contents
function(_bd_recipe_sig recipe_dir os arch out)
    set(_BD_ENGINE_REV 4)
    set(_sig "${_BD_ENGINE_REV}|${os}|${arch}")
    file(GLOB_RECURSE _files "${recipe_dir}/*")
    list(SORT _files)
    foreach(_file ${_files})
        # meta.cmake describes how the dep is consumed, not how it is built,
        # so it is excluded from the build signature.
        if(_file STREQUAL "${recipe_dir}/meta.cmake")
            continue()
        endif()
        # The wasm overlay (wasm.cmake, patch/wasm/) is used only for wasm builds,
        # so it doesn't change the signatures of the other platforms
        if(NOT os STREQUAL "wasm" AND (_file STREQUAL "${recipe_dir}/wasm.cmake" OR _file MATCHES "^${recipe_dir}/patch/wasm/"))
            continue()
        endif()
        # Same for the android overlay (android.cmake, patch/android/)
        if(NOT os STREQUAL "android" AND (_file STREQUAL "${recipe_dir}/android.cmake" OR _file MATCHES "^${recipe_dir}/patch/android/"))
            continue()
        endif()
        file(SHA256 "${_file}" _hash)
        string(APPEND _sig "|${_hash}")
    endforeach()
    string(SHA256 _sig "${_sig}")
    set(${out} "${_sig}" PARENT_SCOPE)
endfunction()

function(build_dep)
    cmake_parse_arguments(BD "" "NAME;RECIPE_DIR;OS;ARCH;WORK;INSTALL_DIR;CACHE;CONFIG;STATIC" "DEPENDS_PREFIXES" ${ARGN})

    if(NOT BD_CONFIG)
        set(BD_CONFIG "RelWithDebInfo")
    endif()

    if(NOT BD_CONFIG MATCHES "^(Debug|Release|RelWithDebInfo|MinSizeRel)$")
        message(FATAL_ERROR "[${BD_NAME}] invalid CONFIG '${BD_CONFIG}' (expected a CMake build type)")
    endif()

    # Clear existing DEP_* variables so recipes do not leak into each other
    get_cmake_property(_allvars VARIABLES)
    foreach(_v ${_allvars})
        if(_v MATCHES "^DEP_")
            unset(${_v})
        endif()
    endforeach()

    if(BD_STATIC)
        set(DEP_STATIC ON)
    endif()

    # Read the recipe
    include("${BD_RECIPE_DIR}/spec.cmake")

    # The wasm overlay of the recipe: DEP_CMAKE_ARGS_WASM, DEP_PATCHES_WASM (patch/wasm/)
    if(BD_OS STREQUAL "wasm" AND EXISTS "${BD_RECIPE_DIR}/wasm.cmake")
        include("${BD_RECIPE_DIR}/wasm.cmake")
    endif()

    # The android overlay of the recipe: DEP_CMAKE_ARGS_ANDROID, DEP_PATCHES_ANDROID (patch/android/)
    if(BD_OS STREQUAL "android" AND EXISTS "${BD_RECIPE_DIR}/android.cmake")
        include("${BD_RECIPE_DIR}/android.cmake")
    endif()

    # Apply platform-specific overrides
    string(TOUPPER "${BD_OS}" _os)
    foreach(_key CMAKE_ARGS PATCHES)
        if(DEFINED DEP_${_key}_${_os})
            list(APPEND DEP_${_key} ${DEP_${_key}_${_os}})
        endif()
    endforeach()
    if(BD_STATIC)
        include("${BD_RECIPE_DIR}/meta.cmake")
        if(BD_OS STREQUAL "macos" AND CMAKE_OSX_DEPLOYMENT_TARGET)
            set(DEP_MACOS_DEPLOYMENT_TARGET "${CMAKE_OSX_DEPLOYMENT_TARGET}")
        endif()
    endif()

    # Detect if there the recipe was alredy built
    _bd_recipe_sig("${BD_RECIPE_DIR}" "${BD_OS}" "${BD_ARCH}" _build_sig)
    set(_build_sig "${_build_sig}|${BD_CONFIG}")
    if(BD_STATIC)
        file(SHA256 "${BD_RECIPE_DIR}/meta.cmake" _static_meta_sig)
        string(APPEND _build_sig "|static|${_static_meta_sig}|${DEP_MACOS_DEPLOYMENT_TARGET}")
    endif()
    set(_build_stamp "${BD_INSTALL_DIR}/.build_stamp")
    if(EXISTS "${_build_stamp}")
        file(READ "${_build_stamp}" _prev_sig)
        if(_prev_sig STREQUAL "${_build_sig}")
            message(STATUS "[${BD_NAME}] up-to-date (recipe unchanged), skipping build")
            _bd_fixup_installed("${BD_OS}" "${BD_NAME}" "${BD_INSTALL_DIR}" "${BD_DEPENDS_PREFIXES}")
            return()
        endif()
    endif()

    find_program(GIT NAMES git REQUIRED)

    if(NOT BD_CACHE)
        _bd_resolve_cache(BD_CACHE)
    endif()

    set(SRC "${BD_WORK}/src")
    set(BUILD "${BD_WORK}/build")
    file(REMOVE_RECURSE "${BD_WORK}")
    file(MAKE_DIRECTORY "${BD_WORK}")

    # Get sources
    set(_download_dir "${BD_CACHE}/downloads/${BD_NAME}")
    get_filename_component(_basename "${DEP_SOURCE_URL}" NAME)
    set(_archive "${_download_dir}/${_basename}")
    if(EXISTS "${_archive}")
        file(SHA256 "${_archive}" _got_sha256)
        if(NOT _got_sha256 STREQUAL "${DEP_SOURCE_SHA256}")
            message(FATAL_ERROR "[${BD_NAME}] cached ${_basename} SHA256 mismatch: ${_got_sha256} != ${DEP_SOURCE_SHA256}")
        endif()
        message(STATUS "[${BD_NAME}] cached ${_basename}")
    else()
        file(MAKE_DIRECTORY "${_download_dir}")
        message(STATUS "[${BD_NAME}] fetch ${DEP_SOURCE_URL}")
        set(_repo_root "${_BD_REPO_ROOT}")
        set(_version "${DEP_VERSION}")

        # First try our own presaved mirror,
        # if the depencency is new, then fetch from upstream
        # NOTE: some hosts do not like github CI IPs, you may need a workaround to get
        # tarballs into the system
        _bd_mirror("${_repo_root}" _mirror)
        set(_urls "")
        if(_mirror)
            _bd_src_ext("${_basename}" _ext)
            list(APPEND _urls "${_mirror}/${BD_NAME}-${_version}-src.${_ext}")
        endif()
        list(APPEND _urls "${DEP_SOURCE_URL}")
        _bd_fetch("${_archive}" "${DEP_SOURCE_SHA256}" ${_urls})
    endif()

    # Extract the source archive
    set(_extract_dir "${BD_WORK}/extract")
    file(MAKE_DIRECTORY "${_extract_dir}")
    file(ARCHIVE_EXTRACT INPUT "${_archive}" DESTINATION "${_extract_dir}")
    file(GLOB _top LIST_DIRECTORIES true "${_extract_dir}/*")
    list(LENGTH _top _top_count)
    if(_top_count EQUAL 1)
        list(GET _top 0 _source_root)
        file(RENAME "${_source_root}" "${SRC}")
    else()
        file(RENAME "${_extract_dir}" "${SRC}")
    endif()

    # Apply patches
    foreach(_patch ${DEP_PATCHES})
        message(STATUS "[${BD_NAME}] patch ${_patch}")
        _bd_run(${CMAKE_COMMAND} -E env GIT_DIR=${BD_WORK}/.no-such-repo
                ${GIT} apply --whitespace=nowarn "${BD_RECIPE_DIR}/${_patch}" WORKING_DIRECTORY "${SRC}")
        file(SHA256 "${BD_RECIPE_DIR}/${_patch}" _patch_hash)
        string(SUBSTRING "${_patch_hash}" 0 8 _patch_hash)
        message(STATUS "[${BD_NAME}] patch ${_patch} applied (${_patch_hash})")
    endforeach()

    # Build and install
    set(INSTALL "${BD_INSTALL_DIR}")
    if(NOT DEFINED DEP_MACOS_DEPLOYMENT_TARGET)
        # DM: should this be configurable?
        set(DEP_MACOS_DEPLOYMENT_TARGET "12.0")
    endif()

    # If the recipe has a build.cmake, run it
    if(EXISTS "${BD_RECIPE_DIR}/build.cmake")
        include("${BD_RECIPE_DIR}/build.cmake")
    # Otherwise, assume a standard CMake project
    else()
        set(_cmake_source_dir "${SRC}")
        if(DEP_CMAKE_SOURCE_SUBDIR)
            set(_cmake_source_dir "${SRC}/${DEP_CMAKE_SOURCE_SUBDIR}")
        endif()
        _bd_cmake_build("${_cmake_source_dir}")
    endif()

    # Install license files
    if(DEFINED DEP_LICENSE_FILES)
        file(MAKE_DIRECTORY "${INSTALL}/licenses")
        foreach(_license_file ${DEP_LICENSE_FILES})
            file(COPY "${SRC}/${_license_file}" DESTINATION "${INSTALL}/licenses")
        endforeach()
    endif()

    # Fix-up installed libraries
    _bd_fixup_installed("${BD_OS}" "${BD_NAME}" "${INSTALL}" "${BD_DEPENDS_PREFIXES}")

    _bd_check_tool_layout("${BD_RECIPE_DIR}" "${BD_NAME}" "${INSTALL}")

    # Record the build signature
    file(WRITE "${_build_stamp}" "${_build_sig}")
endfunction()
