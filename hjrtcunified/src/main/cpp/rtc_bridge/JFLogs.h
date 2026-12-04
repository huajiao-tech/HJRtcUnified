//***********************************************************************************//
//HJMedia FRAMEWORK SOURCE;
//AUTHOR:
//CREATE TIME:
//***********************************************************************************//
#pragma once
#include "HJLog.h"
#include "spdlog/fmt/fmt.h"

//***********************************************************************************//
#define HJFMT(msg, ...) fmt::format(msg, ##__VA_ARGS__)

// use fmt lib, e.g. LOG_WARN("warn log, {1}, {1}, {2}", 1, 2);
#define JFLogt(msg, ...) HJLogt(HJFMT(msg, ##__VA_ARGS__))
#define JFLogd(msg, ...) HJLogd(HJFMT(msg, ##__VA_ARGS__))
#define JFLogi(msg, ...) HJLogi(HJFMT(msg, ##__VA_ARGS__))
#define JFLogw(msg, ...) HJLogw(HJFMT(msg, ##__VA_ARGS__))
#define JFLoge(msg, ...) HJLoge(HJFMT(msg, ##__VA_ARGS__))
#define JFLoga(msg, ...) HJLoga(HJFMT(msg, ##__VA_ARGS__))
#define JFLogf(msg, ...) HJLogf(HJFMT(msg, ##__VA_ARGS__))

//period log
//#define HJFPERLogi(msg, ...) HJPERIOD_RUN2([&](){HJFLogi(msg, ##__VA_ARGS__);})
#define HJFPERLogi(msg, ...) HJPER2Logi(HJFMT(msg, ##__VA_ARGS__))
