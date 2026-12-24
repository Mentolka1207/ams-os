# Кросс-сборка для CMake: то же, что /build/cross.ini для meson. Нужен Qt и программам на нём.
set(CMAKE_SYSTEM_NAME Linux)
string(REGEX REPLACE "-.*" "" CMAKE_SYSTEM_PROCESSOR "$ENV{TARGET}")
set(CMAKE_SYSROOT /sysroot)
set(CMAKE_C_COMPILER "$ENV{TARGET}-gcc")
set(CMAKE_CXX_COMPILER "$ENV{TARGET}-g++")
set(CMAKE_FIND_ROOT_PATH /sysroot)
# Программы берём с хоста и из /tools, библиотеки и заголовки только из AMS.
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)
set(QT_HOST_PATH /tools)
set(WaylandScanner_EXECUTABLE /tools/bin/wayland-scanner CACHE FILEPATH "")
