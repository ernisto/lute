#ifdef _WIN32
#define EXPORT __declspec(dllexport)
#else
#define EXPORT __attribute__((visibility("default")))
#endif

typedef int (*int_callback)(int);

EXPORT int call_int_callback(int_callback callback, int value)
{
    return callback(value) + 1;
}

static int busy = 0;

// Returns -1 while a previous call has not finished, e.g. when a callback error skipped the rest of it.
EXPORT int call_guarded(int_callback callback, int value)
{
    if (busy)
        return -1;

    busy = 1;
    int result = callback(value);
    busy = 0;

    return result;
}

// Returns the string's length, or -1 for NULL.
EXPORT int string_length(const char* str)
{
    if (!str)
        return -1;

    int length = 0;
    while (str[length])
        length++;

    return length;
}

EXPORT void uppercase_in_place(char* str)
{
    for (; *str; str++)
    {
        if (*str >= 'a' && *str <= 'z')
            *str -= 'a' - 'A';
    }
}

static int_callback storedCallback = 0;

EXPORT void store_callback(int_callback callback)
{
    storedCallback = callback;
}

EXPORT int call_stored_callback(int value)
{
    return storedCallback ? storedCallback(value) : -1;
}

EXPORT long long add_int64(long long a, long long b)
{
    return a + b;
}

EXPORT unsigned long long max_uint64(void)
{
    return ~0ULL;
}

struct point
{
    char tag;
    int x;
    int y;
};

EXPORT int point_sum(struct point p)
{
    return p.tag + p.x + p.y;
}

EXPORT struct point make_point(char tag, int x, int y)
{
    struct point p = {tag, x, y};
    return p;
}

EXPORT const char* greeting(void)
{
    return "hello from c";
}

EXPORT void* null_pointer(void)
{
    return 0;
}

EXPORT int* same_pointer(int* pointer)
{
    return pointer;
}

EXPORT void fill_ints(int* out, int count)
{
    for (int i = 0; i < count; i++)
        out[i] = i * 10;
}
