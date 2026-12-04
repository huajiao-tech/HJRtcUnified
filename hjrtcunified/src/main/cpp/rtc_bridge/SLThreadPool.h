#pragma once

#include "SLPrerequisites.h"
#include <future>
#include <deque>

NS_SL_BEGIN

using SLThreadTaskFunc = std::function<int()>;
class SLTaskWrapper
{
public:
	SP_DEFINE_CREATE(SLTaskWrapper);
    int m_id = 0;
    int64_t m_targetTime = 0;
	SLThreadTaskFunc m_func = nullptr;
	std::shared_ptr<std::promise<int>> m_promise = nullptr;
};

class SLThreadPool
{
public:

	using RunFunc = SLThreadTaskFunc;

	using SLTaskWrapperIt = std::deque<SLTaskWrapper::Ptr>::iterator;

	SP_DEFINE_CREATE(SLThreadPool);

	SLThreadPool();
	virtual ~SLThreadPool();

	//before start, or thread kernal call modify
	void setTimeout(int64_t i_time_out);
	//before start
	void setBeginFunc(SLThreadTaskFunc i_func);
	void setEndFunc(SLThreadTaskFunc i_func);
	void setRunFunc(RunFunc i_func);

	int  start();
	void done();
    void asyncClear(SLThreadTaskFunc task, int i_id);
	void async(SLThreadTaskFunc task, int64_t i_delayTime = 0);
	int sync(SLThreadTaskFunc task);
    void clearAllMsg();
	std::mutex& getMutex();
protected:
	int threadFun();
private:
	void priClearTask(int i_id);
	void priEnterTask(const SLThreadTaskFunc& task, std::shared_ptr<std::promise<int>> i_promise = nullptr, int64_t i_delayTime = 0, int i_id = 0);
	static void priThreadFun(void* argc);
	void priWaitFor();
	void priDone();
	bool priIsQuit();
	SLTaskWrapper::Ptr priGetTaskWrapper();
	int priProcTask();
	std::deque<SLTaskWrapper::Ptr> m_task_queue;
	int64_t m_time_out = 100;

	SLThreadTaskFunc m_begin_func = nullptr;
	SLThreadTaskFunc m_end_func = nullptr;
	RunFunc m_run_func = nullptr;

	std::thread m_worker_thread;
	std::mutex m_mutex;
	std::condition_variable m_cv;
	bool m_bQuit = false;

	std::thread::id m_threadId;
	std::atomic<bool> m_Ready{false};
};

class SLThreadTimer : public SLThreadPool
{
public:
    SP_DEFINE_CREATE(SLThreadTimer);
    SLThreadTimer();
	virtual ~SLThreadTimer();
    int startSchedule(int64_t i_interval, RunFunc i_func);

private:
    int64_t m_startTime = 0;
    int64_t m_statIdx = 0;
    int64_t m_nextTime = 0;

};

NS_SL_END
