cmake_minimum_required(VERSION 3.10.2)
project(quickjs_napi LANGUAGES C CXX)

set(CMAKE_C_STANDARD 11)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

set(QUICKJS_DIR ${CMAKE_CURRENT_SOURCE_DIR}/quickjs)

add_library(quickjs_core STATIC
    ${QUICKJS_DIR}/quickjs.c
    ${QUICKJS_DIR}/libregexp.c
    ${QUICKJS_DIR}/libunicode.c
    ${QUICKJS_DIR}/cutils.c
    ${QUICKJS_DIR}/libbf.c
)

target_include_directories(quickjs_core PUBLIC ${QUICKJS_DIR})
target_compile_definitions(quickjs_core PRIVATE
    _GNU_SOURCE
    CONFIG_VERSION="2021-03-27"
)
target_compile_options(quickjs_core PRIVATE
    -O2
    -fPIC
    -funsigned-char
    -Wno-sign-compare
    -Wno-unused-parameter
    -Wno-missing-field-initializers
    -Wno-unused-function
    -Wno-unused-variable
)

add_library(quickjs_napi SHARED
    quickjs_napi.cpp
)

target_include_directories(quickjs_napi PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}
    ${QUICKJS_DIR}
)

target_compile_options(quickjs_napi PRIVATE
    -O2
    -fPIC
    -fexceptions
)

target_link_libraries(quickjs_napi PUBLIC
    quickjs_core
    ace_napi.z
    hilog_ndk.z
    m
    dl
    pthread
)
