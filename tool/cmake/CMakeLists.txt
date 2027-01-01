cmake_minimum_required(VERSION 3.22)
project(mneme_transcribe_android)

# Android release wrapper around the pinned transcribe.cpp tree. A wrapper
# (rather than CMAKE_PROJECT_TOP_LEVEL_INCLUDES, which runs before
# subdirectory targets exist) is the only injectable point that runs after
# every target is created.
if(NOT DEFINED TRANSCRIBE_SOURCE_DIR)
    message(FATAL_ERROR "Pass -DTRANSCRIBE_SOURCE_DIR=<transcribe.cpp checkout>")
endif()

# Apply local patches to a build-local copy so the pinned
# third_party/transcribe.cpp submodule worktree stays clean.
# Patch stack:
#   01-gigaam-v4-streaming-pr313.patch
#       Upstream https://github.com/handy-computer/transcribe.cpp/pull/313
#       (head 1ae012053d); delete once merged upstream.
#   02-gigaam-v4-legacy-gguf-streaming.patch
#       Enables streaming on locked GigaAM-v4 GGUFs predating PR #313; delete
#       once handy-computer republishes GGUFs with stt.gigaam.streaming.* keys.
#   03-gigaam-phrase-boost.patch
#       Rebased ContextGraph phrase boosting (+ beam search & streaming wiring).
#   04-gigaam-acoustic-rescore.patch
#       Bounded fp16 encoder history + RNN-T contrastive acoustic span rescoring.
file(GLOB _mneme_patches "${CMAKE_CURRENT_LIST_DIR}/patches/*.patch")
list(SORT _mneme_patches)
set(_mneme_patched_src "${CMAKE_BINARY_DIR}/transcribe-src")
if(_mneme_patches)
    file(REMOVE_RECURSE "${_mneme_patched_src}")
    file(COPY "${TRANSCRIBE_SOURCE_DIR}/"
         DESTINATION "${_mneme_patched_src}"
         PATTERN ".git" EXCLUDE)
    find_program(_patch_exe patch REQUIRED)
    foreach(_mneme_patch IN LISTS _mneme_patches)
        get_filename_component(_patch_name "${_mneme_patch}" NAME)
        message(STATUS "mneme: applying patch ${_patch_name}")
        execute_process(
            COMMAND "${_patch_exe}" -p1 -i "${_mneme_patch}"
            WORKING_DIRECTORY "${_mneme_patched_src}"
            RESULT_VARIABLE _patch_rc
        )
        if(NOT _patch_rc EQUAL 0)
            message(FATAL_ERROR "Failed to apply ${_patch_name} (exit ${_patch_rc})")
        endif()
    endforeach()
    set(_transcribe_src "${_mneme_patched_src}")
else()
    set(_transcribe_src "${TRANSCRIBE_SOURCE_DIR}")
endif()

# Enable ARMv8.2-A dotprod + fp16 on Android arm64-v8a for ~2-3x faster Q8_0
# inference. Intentionally omit +i8mm: __ARM_FEATURE_MATMUL_INT8 disables
# ggml's tinyBLAS kernels (upstream transcribe.cpp #194), slowing Q8_0 down.
if(ANDROID AND ANDROID_ABI STREQUAL "arm64-v8a" AND NOT DEFINED CACHE{GGML_CPU_ARM_ARCH})
    set(GGML_CPU_ARM_ARCH "armv8.2-a+dotprod+fp16" CACHE STRING "" FORCE)
    message(STATUS "mneme: Android arm64 uses GGML_CPU_ARM_ARCH=${GGML_CPU_ARM_ARCH}")
endif()

add_subdirectory("${_transcribe_src}" transcribe)

# The tree addresses its public headers via CMAKE_SOURCE_DIR, which is
# this wrapper when nested: re-point the public include path at the
# real tree (the dangling original entry is harmless).
target_include_directories(
    transcribe
    PUBLIC
        $<BUILD_INTERFACE:${_transcribe_src}/include>)

# Android ships plain .so names: versioned files never reach the APK and
# the loader resolves each dependency by exact filename. NO_SONAME alone
# clears the versioned files but leaves dependents recording the relative
# link path, so each target also gets an explicit plain SONAME (recorded
# in dependents as a basename). Desktop builds configure the tree
# directly and keep versions.
if(ANDROID)
    foreach(_tgt transcribe ggml ggml-base ggml-cpu)
        if(TARGET ${_tgt})
            set_target_properties(
                ${_tgt}
                PROPERTIES NO_SONAME ON LINK_OPTIONS "-Wl,-soname,lib${_tgt}.so")
            message(STATUS "mneme: ${_tgt} builds unversioned for Android")
        endif()
    endforeach()
endif()

option(MNEME_BUILD_BENCH_TOOLS "Build native GigaAM encoder-cache benchmark CLI" OFF)
if(MNEME_BUILD_BENCH_TOOLS)
    find_package(Threads REQUIRED)
    add_executable(mneme_gigaam_eval "${CMAKE_CURRENT_LIST_DIR}/mneme_gigaam_eval.cpp")
    target_compile_features(mneme_gigaam_eval PRIVATE cxx_std_17)
    target_include_directories(mneme_gigaam_eval PRIVATE "${_transcribe_src}/src" "${_transcribe_src}/include")
    target_link_libraries(mneme_gigaam_eval PRIVATE transcribe ggml Threads::Threads)
endif()
