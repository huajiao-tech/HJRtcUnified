#ifndef SL_PREREQUISITES_H_20211215
#define SL_PREREQUISITES_H_20211215

#include <deque>
#include <map>
#include <sstream>
#include <string>
#include <memory>
#include <chrono>

#define NS_SL_BEGIN		namespace SL{
#define NS_SL_END		}
#define NS_SL_USING		using namespace SL;

#ifdef WIN32_LIB
	#ifdef _DEBUG
		#define DEBUG_NEW_MEMORY_CHECK new(_NORMAL_BLOCK, __FILE__, __LINE__)
	#else
		#define DEBUG_NEW_MEMORY_CHECK new
	#endif
#else
		#define DEBUG_NEW_MEMORY_CHECK new
#endif

#define SL_NEW DEBUG_NEW_MEMORY_CHECK

NS_SL_BEGIN

class SLLog;
class SLLogManager;
class SLTimer;
class SLThread;
class SLAny;
class SLThreadRef;
class SLBuffer;

typedef std::string _StringBase;
typedef std::basic_stringstream<char, std::char_traits<char>, std::allocator<char> > _StringStreamBase;

typedef _StringBase String;
typedef _StringStreamBase StringStream;
typedef StringStream stringstream;

typedef std::deque<SLAny *>    SLAnyDeque;
typedef SLAnyDeque::iterator SLAnyDequeIt;

typedef std::vector<std::string>									MTStringList;
typedef std::vector<std::string>::iterator							MTStringListIterator;
typedef std::vector<int>											MTIntList;
typedef std::vector<float>									    	MTRealList;
typedef std::map<std::string, int>									MTStringIndexList;
typedef std::map<int, std::string>									MTIndexStringList;

typedef std::vector<float>     SLFloatArray;
typedef SLFloatArray::iterator SLFloatArrayIt;

typedef std::vector<int>       SLIntArray;
typedef SLIntArray::iterator   SLIntArrayIt;

template <int dims, typename T> class Vector;
typedef Vector<2, float> Vector2;
typedef Vector<2, int> Vector2i;
typedef Vector<3, float> Vector3;
typedef Vector<3, int> Vector3i;
typedef Vector<4, float> Vector4;
typedef Vector<4, float> Vector4f;

typedef std::vector<Vector2>								MTVector2List;
typedef std::vector<Vector2i>								MTVector2iList;
typedef std::map<int, Vector2>							    MTVector2Map;
typedef std::vector<Vector3>								MTVector3List;
typedef std::vector<Vector3i>								MTVector3iList;
typedef std::vector<Vector4>								MTVector4List;
typedef std::vector<Vector4>::iterator					    MTVector4ListIterator;


typedef std::function<void()> SLRunnable;
typedef std::function<int()> SLTask;
typedef std::function<bool()> SLCondition;
typedef std::function<void(uint64_t)> SLTimerRun;
typedef std::function<void(uint64_t, uint64_t)> SLTimerRun2;
typedef std::function<void(int i_ret, const std::string errInfo)> ThreadErrorCb;

template<typename T>
std::string toString(T arg)
{
	std::stringstream ss;
	ss << arg;
	return ss.str();
}

#define SL_TOSTR(value) SL::toString(value)
std::string format(const char* format, ...);

NS_SL_END

const SL::String BLANKSTRING;

#define SL_EXCEPTION_INTERNAL(info) \
	SL_EXCEPT(Exception::ERR_INVALIDPARAMS, info, info);

//#define CC_SAFE_DELETE(p)           do { if(p) { delete (p); (p) = NULL; } } while(0)
//#define CC_SAFE_FREE(p)             do { if(p) { free(p); (p) = NULL; } } while(0)
//#define CC_SAFE_RELEASE(p)          do { if(p) { (p)->release(); } } while(0)
//#define CC_SAFE_RELEASE_NULL(p)     do { if(p) { (p)->release(); (p) = NULL; } } while(0)

//#define CC_BREAK_IF(cond)           if(cond) break

#define SL_SAFE_DELETE(p)           do { if(p) { delete (p); (p) = NULL; } } while(0)
#define SL_SAFE_RELEASE(p)			do { if(p) { (p)->release(); (p) = NULL; } } while(0)
#define SL_SAFE_DONE(p)             do { if(p) { (p)->done(); }} while(0)
#define SL_OBJECT_RELEASE(obj)      do { if(obj) { (obj)->done(); (obj)->release(); (obj) = NULL;} } while(false)
#define SL_SAFE_RETAIN(p)           do { if(p) { (p)->retain(); } } while(0)
#define SL_SAFE_DELETE_ARRAY(p)     do { if(p) { delete[] (p); (p) = NULL; } } while(0)

#define TESTING_MEMORY_LEAK			1
#if TESTING_MEMORY_LEAK
#define SL_MEMORY_LEAK(size)		{ char*p = new char[size]; }
#else
#define SL_MEMORY_LEAK(size)
#endif

#define SL_SLEEP(n) std::this_thread::sleep_for(std::chrono::milliseconds(n))

#define SpDeclare(A) using Sp ## A = std::shared_ptr<A>
#define SpDefine(A)  std::make_shared<A>()

#define SL_LOCK(name) std::lock_guard<std::mutex> lock(name);

#define SP_DEFINE_CREATE(ClassType)             \
	using Ptr = std::shared_ptr<ClassType>;     \
    using Wtr = std::weak_ptr<ClassType>; \
    static std::shared_ptr<ClassType> Create() {      \
        return std::make_shared<ClassType>();         \
    } \
    static Ptr GetPtrFromWtr(Wtr i_wr) { \
        Ptr ptr = nullptr; \
        do \
        { \
	        if (!i_wr.expired()) \
	        { \
		        ptr = i_wr.lock(); \
		        if (!ptr) \
		        { \
			        break;\
		        } \
	        } \
	        else \
	        { \
		        break; \
	        } \
        } while (false);\
        return ptr;\
    }\

#define GET_CURRENT_MILLSEC()		((uint64_t)(std::chrono::time_point_cast<std::chrono::milliseconds>(std::chrono::system_clock::now()).time_since_epoch().count()))

#endif