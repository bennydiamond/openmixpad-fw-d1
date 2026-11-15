cmake_minimum_required(VERSION 3.15)
project(runner LANGUAGES CXX)

set(BINARY_NAME "mixpad_flutter_gui")

cmake_policy(SET CMP0063 NEW)

set(CMAKE_INSTALL_RPATH "$ORIGIN/lib")

# Root filesystem for cross-building.
if(FLUTTER_TARGET_PLATFORM_SYSROOT)
  set(CMAKE_SYSROOT ${FLUTTER_TARGET_PLATFORM_SYSROOT})
  set(CMAKE_FIND_ROOT_PATH ${CMAKE_SYSROOT})
  set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
  set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)
  set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
  set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)

  # Basically we use this include when we got the following error:
  #  fatal error: 'bits/c++config.h' file not found
  if(FLUTTER_TARGET_PLATFORM_SYSROOT)
    include_directories(SYSTEM ${FLUTTER_SYSTEM_INCLUDE_DIRECTORIES})
  endif()
endif()

# The device sysroot only applies when cross-building for the device; a native build (the
# desktop preview in docker/flutter) uses the host toolchain as is. flutter-elinux passes
# FLUTTER_TARGET_PLATFORM_SYSROOT for cross builds.
if(FLUTTER_TARGET_PLATFORM_SYSROOT)
  # MIXPAD_DEVICE_SYSROOT overrides the location when the app is built from a copy.
  if(DEFINED ENV{MIXPAD_DEVICE_SYSROOT})
    set(SYSROOT_DIR "$ENV{MIXPAD_DEVICE_SYSROOT}")
  else()
    get_filename_component(SYSROOT_DIR
      "${CMAKE_CURRENT_SOURCE_DIR}/../../../../mixpad_d1_backup/rootfs_tree" ABSOLUTE)
  endif()
  set(CMAKE_SYSROOT ${SYSROOT_DIR})
  link_directories(
    ${SYSROOT_DIR}/lib
    ${SYSROOT_DIR}/rom/usr/lib
    ${SYSROOT_DIR}/rom/usr/share/libflutter
  )
  # --allow-shlib-undefined: libEGL.so.1 and friends are thin wrappers that depend on the Mali driver
  # (libmali.so.1), which is proprietary and is not in sysroot/. Linking does not need it; the device
  # has it at run time. Undefined symbols in our own objects are still errors.
  add_link_options(
    "-Wl,--allow-shlib-undefined"
    "-Wl,-rpath-link=${SYSROOT_DIR}/lib"
    "-Wl,-rpath-link=${SYSROOT_DIR}/rom/usr/lib"
    "--sysroot=${SYSROOT_DIR}"
  )
endif()

# Configure build options.
if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
  set(CMAKE_BUILD_TYPE "Debug" CACHE
    STRING "Flutter build mode" FORCE)
  set_property(CACHE CMAKE_BUILD_TYPE PROPERTY STRINGS
    "Debug" "Profile" "Release")
endif()

# Configure build option to target backend.
if (NOT FLUTTER_TARGET_BACKEND_TYPE)
  set(FLUTTER_TARGET_BACKEND_TYPE "wayland" CACHE
    STRING "Flutter target backend type" FORCE)
  set_property(CACHE FLUTTER_TARGET_BACKEND_TYPE PROPERTY STRINGS
    "wayland" "gbm" "eglstream" "x11")
endif()

# Compilation settings that should be applied to most targets.
function(APPLY_STANDARD_SETTINGS TARGET)
  target_compile_features(${TARGET} PUBLIC cxx_std_17)
  target_compile_options(${TARGET} PRIVATE -Wall -Werror)
  target_compile_options(${TARGET} PRIVATE "$<$<NOT:$<CONFIG:Debug>>:-O3>")
  target_compile_definitions(${TARGET} PRIVATE "$<$<NOT:$<CONFIG:Debug>>:NDEBUG>")
endfunction()

set(FLUTTER_MANAGED_DIR "${CMAKE_CURRENT_SOURCE_DIR}/flutter")

# Flutter library and tool build rules.
add_subdirectory(${FLUTTER_MANAGED_DIR})

# Application build.
#
# `make flutter` sets MIXPAD_FLUTTER_APP_SO_ONLY=1 because it only wants the Dart AOT library
# (libapp.so), which flutter-elinux writes before it starts this native build. The native runner is
# not used from that build, and it cannot be linked here: the host toolchain's headers are newer
# than the device's libc (undefined __isoc23_strtol, std::__throw_bad_array_new_length). In that
# mode the runner stays defined (plugins link against it) but is left out of the default build and
# of the install step, so the whole flutter-elinux build succeeds.
set(APP_SO_ONLY OFF)
if("$ENV{MIXPAD_FLUTTER_APP_SO_ONLY}" STREQUAL "1")
  set(APP_SO_ONLY ON)
endif()
if(APP_SO_ONLY)
  add_subdirectory("runner" EXCLUDE_FROM_ALL)
else()
  add_subdirectory("runner")
endif()

# Generated plugin build rules, which manage building the plugins and adding
# them to the application.
include(flutter/generated_plugins.cmake)

# === Installation ===
# By default, "installing" just makes a relocatable bundle in the build
# directory.
set(BUILD_BUNDLE_DIR "${PROJECT_BINARY_DIR}/bundle")
if(CMAKE_INSTALL_PREFIX_INITIALIZED_TO_DEFAULT)
  set(CMAKE_INSTALL_PREFIX "${BUILD_BUNDLE_DIR}" CACHE PATH "..." FORCE)
endif()

# Start with a clean build bundle directory every time.
install(CODE "
  file(REMOVE_RECURSE \"${BUILD_BUNDLE_DIR}/\")
  " COMPONENT Runtime)

set(INSTALL_BUNDLE_DATA_DIR "${CMAKE_INSTALL_PREFIX}/data")
set(INSTALL_BUNDLE_LIB_DIR "${CMAKE_INSTALL_PREFIX}/lib")

if(NOT APP_SO_ONLY)
  install(TARGETS ${BINARY_NAME} RUNTIME DESTINATION "${CMAKE_INSTALL_PREFIX}"
    COMPONENT Runtime)
endif()

install(FILES "${FLUTTER_ICU_DATA_FILE}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_LIBRARY}"
  DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime)
install(FILES "${FLUTTER_EMBEDDER_LIBRARY}"
  DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime)

if(PLUGIN_BUNDLED_LIBRARIES)
  install(FILES "${PLUGIN_BUNDLED_LIBRARIES}"
    DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    COMPONENT Runtime)
endif()

# Fully re-copy the assets directory on each build to avoid having stale files
# from a previous install.
set(FLUTTER_ASSET_DIR_NAME "flutter_assets")
install(CODE "
  file(REMOVE_RECURSE \"${INSTALL_BUNDLE_DATA_DIR}/${FLUTTER_ASSET_DIR_NAME}\")
  " COMPONENT Runtime)
install(DIRECTORY "${PROJECT_BUILD_DIR}/${FLUTTER_ASSET_DIR_NAME}"
  DESTINATION "${INSTALL_BUNDLE_DATA_DIR}" COMPONENT Runtime)

# Install the AOT library on non-Debug builds only.
if(NOT CMAKE_BUILD_TYPE MATCHES "Debug")
  install(FILES "${AOT_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    COMPONENT Runtime)
endif()
