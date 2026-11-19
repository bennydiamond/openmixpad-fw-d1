cmake_minimum_required(VERSION 3.15)
project(runner LANGUAGES C CXX)

if(FLUTTER_TARGET_BACKEND_TYPE MATCHES "gbm")
  add_definitions(-DFLUTTER_TARGET_BACKEND_GBM)
elseif(FLUTTER_TARGET_BACKEND_TYPE MATCHES "eglstream")
  add_definitions(-DFLUTTER_TARGET_BACKEND_EGLSTREAM)
elseif(FLUTTER_TARGET_BACKEND_TYPE MATCHES "x11")
  add_definitions(-DFLUTTER_TARGET_BACKEND_X11)
else()
  add_definitions(-DFLUTTER_TARGET_BACKEND_WAYLAND)
endif()

add_executable(${BINARY_NAME}
  "flutter_window.cc"
  "main.cc"
  "mixpad_media_player.c"
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
)
apply_standard_settings(${BINARY_NAME})
target_link_libraries(${BINARY_NAME} PRIVATE flutter flutter_wrapper_app)
if(NOT CMAKE_SYSROOT)
  target_link_libraries(${BINARY_NAME} PRIVATE pthread dl c)
else()
  set_source_files_properties("mixpad_media_player.c" PROPERTIES
    COMPILE_DEFINITIONS "MIXPAD_HAVE_RK_MEDIA=1"
    COMPILE_OPTIONS "-idirafter;/usr/include;-idirafter;/usr/include/x86_64-linux-gnu;-Wno-deprecated-declarations"
  )
  # The device rootfs has the runtime libraries (libc.so.6, ...) but no development symlinks
  # (libpthread.so, ...), so a plain -lpthread would pick the toolchain's own, newer libpthread.
  # Link the device's libraries by name instead.
  foreach(lib libpthread.so.0 libdl.so.2 libm.so.6 libc.so.6)
    target_link_libraries(${BINARY_NAME} PRIVATE "${CMAKE_SYSROOT}/lib/${lib}")
  endforeach()
  foreach(rlib libavformat.so libavcodec.so libavutil.so libswscale.so libswresample.so libasound.so.2 librga.so)
    target_link_libraries(${BINARY_NAME} PRIVATE "${CMAKE_SYSROOT}/rom/usr/lib/${rlib}")
  endforeach()
  target_link_libraries(${BINARY_NAME} PRIVATE "${CMAKE_SYSROOT}/lib/ld-linux-aarch64.so.1")
  # The device rootfs has no development files, so the static startup helpers (__libc_csu_init,
  # ...) are missing. A toolchain that provides libc_nonshared.a passes its path here.
  if(DEFINED ENV{MIXPAD_LIBC_NONSHARED})
    target_link_libraries(${BINARY_NAME} PRIVATE "$ENV{MIXPAD_LIBC_NONSHARED}")
  endif()
endif()
target_include_directories(${BINARY_NAME} PRIVATE "${CMAKE_SOURCE_DIR}")
add_dependencies(${BINARY_NAME} flutter_assemble)
