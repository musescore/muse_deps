if(BD_OS STREQUAL "windows" OR DEP_STATIC)
    set(LIBTYPE STATIC)
else()
    set(LIBTYPE SHARED)
endif()
set(RECIPE_DIR "${BD_RECIPE_DIR}")
configure_file("${BD_RECIPE_DIR}/CMakeLists.txt.in" "${SRC}/CMakeLists.txt" @ONLY)

_bd_cmake_build("${SRC}")
