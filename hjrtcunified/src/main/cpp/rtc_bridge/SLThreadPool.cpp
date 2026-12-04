#include "SLThreadPool.h"
#include <chrono>

NS_SL_BEGIN

int64_t getCurrentEpochMS() {
        return std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::system_clock::now().time_since_epoch()).count();
    }

int64_t getCurrentMillisecondOrigin() {
        return std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::steady_clock::now().time_since_epoch()).count(); //getCurrentMicrosecondOrigin() / 1000;
    }

int64_t getCurrentSteadyMS()
{
    static const std::atomic<int64_t> s_currentMillisecond_delta(getCurrentEpochMS() - getCurrentMillisecondOrigin());
    return getCurrentMillisecondOrigin() + s_currentMillisecond_delta.load(std::memory_order_acquire);
}

SLThreadPool::SLThreadPool()
{

}
SLThreadPool::~SLThreadPool()
{
	priDone();
}
void SLThreadPool::priThreadFun(void* argc)
{
	SLThreadPool* the = (SLThreadPool*)argc;
	the->threadFun();
}

SLTaskWrapper::Ptr SLThreadPool::priGetTaskWrapper()
{
	SLTaskWrapper::Ptr taskWrapper = nullptr;
	do
	{
		m_threadId = std::this_thread::get_id();
		m_Ready = true;

		std::lock_guard<std::mutex> lock(m_mutex);
		if (m_task_queue.empty())
		{
			break;
		}
        auto it = m_task_queue.begin();
		while (it!= m_task_queue.end())
		{
            if ((*it)->m_targetTime == 0)
            {
				break;
            }
			else if (((*it)->m_targetTime > 0) && (getCurrentSteadyMS()>= (*it)->m_targetTime))
			{
				break;
			}
            it++;
		}
        if (it != m_task_queue.end())
        {
            taskWrapper = *it;
            m_task_queue.erase(it);
        }

	} while (false);
	return taskWrapper;
}
int SLThreadPool::priProcTask()
{
	int i_err = 0;
	do
	{
		while (true)
		{
			SLTaskWrapper::Ptr taskWrapper = priGetTaskWrapper();
			if (taskWrapper)
			{
				i_err = taskWrapper->m_func();
				if (taskWrapper->m_promise)
				{
					taskWrapper->m_promise->set_value(i_err);
				}
			}
			else
			{
				break;
			}
			if (priIsQuit())
			{
				break;
			}
		}
	} while (false);
	return i_err;
}
void SLThreadPool::priWaitFor()
{
	std::unique_lock<std::mutex> lk(m_mutex);
	m_cv.wait_for(lk, std::chrono::milliseconds(m_time_out), [this]()
		{
			bool bWaitUtil = false;
			do
			{
				if (m_bQuit)
				{
					bWaitUtil = true;
					break;
				}
				bWaitUtil = !m_task_queue.empty();
			} while (false);
			return bWaitUtil;
		});
}

int SLThreadPool::threadFun()
{
	int i_err = 0;
	do
	{
		if (m_begin_func)
		{
			m_begin_func();
		}
		while (true)
		{
			i_err = priProcTask();
			if (i_err < 0)
			{
				break;
			}

			if (m_run_func)
			{
				m_run_func();
			}

			if (m_time_out > 0)
			{
				priWaitFor();
			}

			if (priIsQuit())
			{
				break;
			}
		}
	} while (false);

	if (m_end_func)
	{
		m_end_func();
	}
	return i_err;
}
void SLThreadPool::setTimeout(int64_t i_time_out)
{
	m_time_out = i_time_out;
}
void SLThreadPool::setBeginFunc(SLThreadTaskFunc i_func)
{
	m_begin_func = i_func;
}
void SLThreadPool::setEndFunc(SLThreadTaskFunc i_func)
{
	m_end_func = i_func;
}
void SLThreadPool::setRunFunc(RunFunc i_func)
{
	m_run_func = i_func;
}
int  SLThreadPool::start()
{
	int i_err = 0;
	do
	{
		m_worker_thread = std::thread(priThreadFun, this);
		if (!m_worker_thread.joinable())
		{
			i_err = -1;
			break;
		}

        while (!m_Ready)
        {
            std::this_thread::sleep_for(std::chrono::milliseconds(2));
        }

	} while (false);
	return i_err;
}
std::mutex& SLThreadPool::getMutex()
{
	return m_mutex;
}
bool SLThreadPool::priIsQuit()
{
	std::lock_guard<std::mutex> lock(m_mutex);
	return m_bQuit;
}
void SLThreadPool::priDone()
{
	if (m_worker_thread.joinable())
	{
		{
			std::lock_guard<std::mutex> lock(m_mutex);
			m_bQuit = true;
		}
		m_cv.notify_one();

		m_worker_thread.join();
	}
}
void SLThreadPool::done()
{
	priDone();
}
void SLThreadPool::priEnterTask(const SLThreadTaskFunc& task, std::shared_ptr<std::promise<int>> i_promise, int64_t i_delayTime, int i_id)
{
	std::lock_guard<std::mutex> lock(m_mutex);

	SLTaskWrapper::Ptr wrapper = std::make_shared<SLTaskWrapper>();
	wrapper->m_func = task;
	wrapper->m_promise = i_promise;
	wrapper->m_id = i_id;
	if (i_delayTime > 0)
	{
		wrapper->m_targetTime = i_delayTime + getCurrentSteadyMS();
	}
	m_task_queue.push_back(wrapper);
}

void SLThreadPool::priClearTask(int i_id)
{
	std::lock_guard<std::mutex> lock(m_mutex);
	for (auto it = m_task_queue.begin(); it!= m_task_queue.end();)
	{
		if ((*it)->m_id == i_id)
		{
			it = m_task_queue.erase(it);
		}
		else
		{
			it++;
		}
	}
}
void SLThreadPool::clearAllMsg()
{
    std::lock_guard<std::mutex> lock(m_mutex);
    m_task_queue.clear();
}
void SLThreadPool::asyncClear(SLThreadTaskFunc task, int i_id)
{
	//clear the old same tast
	priClearTask(i_id);
    priEnterTask(task, nullptr, 0, i_id);
	m_cv.notify_one();
}
void SLThreadPool::async(SLThreadTaskFunc task, int64_t i_delayTime)
{
	priEnterTask(task, nullptr, i_delayTime, 0);
	m_cv.notify_one();
}
int SLThreadPool::sync(SLThreadTaskFunc task)
{
	int i_err = 0;
	do
	{
		if (!m_Ready)
		{
			i_err = -1;
			break;
		}
		if (std::this_thread::get_id() == m_threadId)
		{
			i_err = task();
		}
		else
		{
			auto promise = std::make_shared<std::promise<int>>();
			std::future<int> future = promise->get_future();
			priEnterTask(task, promise, 0, 0);
			m_cv.notify_one();
			i_err = future.get();
		}
	} while (false);
	return i_err;
}

///////////////////////////////////////////////////////////////

#define USE_FIEXED_TIME 0

SLThreadTimer::SLThreadTimer()
{

}
SLThreadTimer::~SLThreadTimer()
{

}

int SLThreadTimer::startSchedule(int64_t i_interval, RunFunc i_func)
{
    int i_err = 0;
    do
    {
#if USE_FIEXED_TIME
        SLThreadPool::setRunFunc([this, i_interval, i_func]()
        {
            //if (i_func)
            //{
            //     i_func();
            //}
            //int64_t curTime = MTMCurrentSteadyMS();
            //if (m_startTime == 0)
            //{
            //    m_startTime = curTime;
            //}
            //while (curTime >= m_nextTime)
            //{
            //    m_statIdx++;
            //    m_nextTime = m_startTime + m_statIdx * i_interval;
            //}
            //int64_t diff = m_nextTime - curTime;
			//SLThreadPool::setTimeout(diff);
			//return 0;

			if (i_func)
			{
				i_func();
			}
			int64_t curTime = MTMCurrentSteadyMS();
			if (m_startTime == 0)
			{
				m_startTime = curTime;
			}

			int64_t targetTime = m_startTime + i_interval;
			if (targetTime > curTime)
			{
				SLThreadPool::setTimeout((targetTime - curTime));
				m_startTime = targetTime;
			}
			else
			{
				const uint64_t udiff = curTime - targetTime;
				const uint64_t clamped_diff = (udiff > (int64_t)i_interval) ? (uint64_t)udiff : i_interval;
				m_startTime = curTime + (int)(clamped_diff / i_interval) * i_interval;
			}
			return 0;
		});
#else
        SLThreadPool::setTimeout(i_interval);
        SLThreadPool::setRunFunc(i_func);
#endif

        i_err = SLThreadPool::start();
        if (i_err < 0)
        {
            break;
        }
    } while(false);
    return i_err;
}

NS_SL_END
