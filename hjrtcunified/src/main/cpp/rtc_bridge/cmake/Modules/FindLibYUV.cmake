# find_package(PkgConfig QUIET)
# if(PKG_CONFIG_FOUND)
#   pkg_check_modules(YUV QUIET yuv)
# endif()

find_path(
  YUV_INCLUDE_DIR
  NAMES libyuv.h
  HINTS ${MTM_DEPS_DIR}/libyuv
  PATH_SUFFIXES include)
get_filename_component(YUV_DIR ${YUV_INCLUDE_DIR} DIRECTORY)
# message(STATUS "MTM_DEPS_DIR=${MTM_DEPS_DIR}, YUV_INCLUDE_DIR=${YUV_INCLUDE_DIR}, YUV_DIR:${YUV_DIR}")

find_library(
  YUV_LIB
  NAMES ${YUV_LIBRARIES} yuv libyuv
  HINTS ${MTM_DEPS_DIR}/libyuv ${MTM_DEPS_DIR}/libyuv/lib
  PATH_SUFFIXES ${ARCHS_NAME})
# message(STATUS "YUV_LIB=${YUV_LIB}")

include(FindPackageHandleStandardArgs)
find_package_handle_standard_args(LibYUV DEFAULT_MSG YUV_INCLUDE_DIR YUV_LIB)
mark_as_advanced(YUV_INCLUDE_DIR YUV_LIB)

if(LIBYUV_FOUND)
  set(LIBYUV_INCLUDE_DIRS ${YUV_INCLUDE_DIR})
  set(LIBYUV_LIBRARIES ${YUV_LIB})
  # message(STATUS "LIBYUV_INCLUDE_DIRS=${LIBYUV_INCLUDE_DIRS}, LIBYUV_LIBRARIES:${LIBYUV_LIBRARIES}")

  if(NOT TARGET LIBYUV)
      if(IS_ABSOLUTE ${LIBYUV_LIBRARIES})
          add_library(LIBYUV UNKNOWN IMPORTED)
          set_target_properties(LIBYUV PROPERTIES IMPORTED_LOCATION ${LIBYUV_LIBRARIES})
          # message(STATUS "UNKNOWN=${LIBYUV_LIBRARIES}")
      else()
          add_library(LIBYUV INTERFACE IMPORTED)
          set_target_properties(LIBYUV PROPERTIES IMPORTED_LIBNAME ${LIBYUV_LIBRARIES})
          # message(STATUS "INTERFACE=${LIBYUV_LIBRARIES}")
      endif()
  endif()
  set_target_properties(LIBYUV PROPERTIES INTERFACE_INCLUDE_DIRECTORIES ${LIBYUV_INCLUDE_DIRS})

  # target_link_libraries(LIBYUV INTERFACE ${LIBYUV_LIBRARIES})
  # target_include_directories(LIBYUV INTERFACE ${LIBYUV_INCLUDE_DIRS})
endif()
