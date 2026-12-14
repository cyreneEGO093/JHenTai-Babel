# SPDX-License-Identifier: GPL-3.0-only
# Build an isolated CPU worker. The runner never loads native OCR code.
cmake_minimum_required(VERSION 3.18)
set(ORT_NAME "onnxruntime-win-x64-1.30.0")
set(ORT_SHA "c6ba983baf5681af108599675d2a89c2d145512d02de28aed0bff177cd0ba949")
set(ORT_ARCHIVE "${CMAKE_BINARY_DIR}/${ORT_NAME}.zip")
if(DEFINED ENV{BABEL_ORT_ARCHIVE})
  set(ORT_ARCHIVE "$ENV{BABEL_ORT_ARCHIVE}")
endif()
if(NOT EXISTS "${ORT_ARCHIVE}")
  file(DOWNLOAD "https://github.com/microsoft/onnxruntime/releases/download/v1.30.0/${ORT_NAME}.zip"
       "${ORT_ARCHIVE}.part" TLS_VERIFY ON EXPECTED_HASH "SHA256=${ORT_SHA}" TIMEOUT 300)
  file(RENAME "${ORT_ARCHIVE}.part" "${ORT_ARCHIVE}")
endif()
file(SHA256 "${ORT_ARCHIVE}" ORT_DIGEST)
if(NOT ORT_DIGEST STREQUAL ORT_SHA)
  message(FATAL_ERROR "Incorrect ONNX Runtime archive")
endif()
file(ARCHIVE_EXTRACT INPUT "${ORT_ARCHIVE}" DESTINATION "${CMAKE_CURRENT_BINARY_DIR}"
     PATTERNS "*/include/*" "*/lib/*.lib" "*/lib/*.dll" "*/LICENSE" "*/ThirdPartyNotices.txt" "*/Privacy.md")
set(ORT_ROOT "${CMAKE_CURRENT_BINARY_DIR}/${ORT_NAME}")
add_executable(BabelOcr worker.cpp)
target_compile_features(BabelOcr PRIVATE cxx_std_17)
target_compile_definitions(BabelOcr PRIVATE NOMINMAX)
target_compile_options(BabelOcr PRIVATE /EHsc /utf-8)
target_link_libraries(BabelOcr PRIVATE "${ORT_ROOT}/lib/onnxruntime.lib")
target_include_directories(BabelOcr PRIVATE "${ORT_ROOT}/include")
add_dependencies(${BINARY_NAME} BabelOcr)
install(TARGETS BabelOcr RUNTIME DESTINATION "${CMAKE_INSTALL_PREFIX}/ocr" COMPONENT Runtime)
install(FILES "${ORT_ROOT}/lib/onnxruntime.dll" "${ORT_ROOT}/lib/onnxruntime_providers_shared.dll"
              "${ORT_ROOT}/LICENSE" "${ORT_ROOT}/ThirdPartyNotices.txt" "${ORT_ROOT}/Privacy.md"
        DESTINATION "${CMAKE_INSTALL_PREFIX}/ocr" COMPONENT Runtime)
