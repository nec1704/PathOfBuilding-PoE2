// Path of Building launcher for macOS
//
// Finds the launcher script (Launch.lua, whose first line is "#@ <Library>"),
// loads lib<Library>.dylib and hands control to its RunLuaFileAsWin entry
// point. This mirrors the Windows launcher from PathOfBuilding-Launcher.

#include <CoreFoundation/CoreFoundation.h>
#include <dlfcn.h>
#include <libgen.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <unistd.h>

#define LIB_NAME_MAX 128

static void ShowError(const char* fmt, ...)
{
	char msg[2048];
	va_list va;
	va_start(va, fmt);
	vsnprintf(msg, sizeof(msg), fmt, va);
	va_end(va);

	fprintf(stderr, "ERROR: %s\n", msg);

	// Also show a dialog, since there is no terminal when started from Finder.
	CFStringRef cfMsg = CFStringCreateWithCString(NULL, msg, kCFStringEncodingUTF8);
	if (cfMsg) {
		CFUserNotificationDisplayAlert(0, kCFUserNotificationStopAlertLevel, NULL, NULL, NULL,
			CFSTR("Path of Building"), cfMsg, NULL, NULL, NULL, NULL);
		CFRelease(cfMsg);
	}
}

// Reads the "#@ <Library>" directive from the first line of a launcher script.
static bool ReadLauncherHeader(const char* path, char* libName)
{
	FILE* f = fopen(path, "rb");
	if (!f) {
		return false;
	}
	char line[256] = { 0 };
	bool ok = fgets(line, sizeof(line), f) != NULL;
	fclose(f);
	if (!ok) {
		return false;
	}

	char* p = line;
	if ((unsigned char)p[0] == 0xEF && (unsigned char)p[1] == 0xBB && (unsigned char)p[2] == 0xBF) {
		p += 3; // UTF-8 BOM
	}
	if (p[0] != '#' || p[1] != '@') {
		return false;
	}
	p += 2;
	while (*p == ' ' || *p == '\t') {
		p++;
	}
	size_t len = strcspn(p, "\r\n");
	while (len > 0 && (p[len - 1] == ' ' || p[len - 1] == '\t')) {
		len--;
	}
	if (len >= 4 && strncasecmp(p + len - 4, ".dll", 4) == 0) {
		len -= 4;
	}
	if (len == 0 || len >= LIB_NAME_MAX) {
		return false;
	}
	memcpy(libName, p, len);
	libName[len] = '\0';
	return true;
}

static bool TryScript(const char* path, char* scriptPath, char* libName)
{
	char resolved[PATH_MAX];
	if (!realpath(path, resolved)) {
		return false;
	}
	if (!ReadLauncherHeader(resolved, libName)) {
		return false;
	}
	strcpy(scriptPath, resolved);
	return true;
}

static bool TryScriptIn(const char* dir, const char* rel, char* scriptPath, char* libName)
{
	char path[PATH_MAX];
	snprintf(path, sizeof(path), "%s/%s", dir, rel);
	return TryScript(path, scriptPath, libName);
}

// Looks for Launch.lua in the places it can live relative to the executable.
static bool FindLaunchScript(const char* exeDir, char* scriptPath, char* libName)
{
	// Installed side by side, or a repository checkout.
	if (TryScriptIn(exeDir, "Launch.lua", scriptPath, libName) ||
		TryScriptIn(exeDir, "src/Launch.lua", scriptPath, libName)) {
		return true;
	}
	// Application bundle: Contents/MacOS/<exe> with scripts in Contents/Resources.
	if (TryScriptIn(exeDir, "../Resources/Launch.lua", scriptPath, libName)) {
		return true;
	}
	// Development build placed in the repository's runtime directory.
	char dirCopy[PATH_MAX];
	strlcpy(dirCopy, exeDir, sizeof(dirCopy));
	if (strcasecmp(basename(dirCopy), "runtime") == 0 &&
		TryScriptIn(exeDir, "../src/Launch.lua", scriptPath, libName)) {
		return true;
	}
	return false;
}

static void* LoadRuntimeLibrary(const char* exeDir, const char* libName, char* libPath)
{
	const char* candidates[] = { "%s/lib%s.dylib", "%s/../Frameworks/lib%s.dylib" };
	for (size_t i = 0; i < sizeof(candidates) / sizeof(candidates[0]); i++) {
		snprintf(libPath, PATH_MAX, candidates[i], exeDir, libName);
		if (access(libPath, F_OK) == 0) {
			void* lib = dlopen(libPath, RTLD_NOW | RTLD_LOCAL);
			if (!lib) {
				ShowError("Could not load '%s':\n%s", libPath, dlerror());
			}
			return lib;
		}
	}
	snprintf(libPath, PATH_MAX, "lib%s.dylib", libName);
	ShowError("Could not find '%s' next to the executable.", libPath);
	return NULL;
}

int main(int argc, char** argv)
{
	char exePath[PATH_MAX];
	uint32_t exePathSize = sizeof(exePath);
	char exeReal[PATH_MAX];
	if (_NSGetExecutablePath(exePath, &exePathSize) != 0 || !realpath(exePath, exeReal)) {
		ShowError("Could not determine the location of the executable.");
		return 1;
	}
	char exeDir[PATH_MAX];
	strlcpy(exeDir, exeReal, sizeof(exeDir));
	strlcpy(exeDir, dirname(exeDir), sizeof(exeDir));

	// Collect the arguments meant for the script. Finder adds "-psn_*" process serial numbers on older macOS.
	char** args = calloc((size_t)argc + 1, sizeof(char*));
	int numArgs = 1;
	char scriptPath[PATH_MAX];
	char libName[LIB_NAME_MAX];
	int firstArg = 1;
	if (argc > 1 && TryScript(argv[1], scriptPath, libName)) {
		firstArg = 2; // An explicit launcher script was given, as with the Windows launcher.
	} else if (!FindLaunchScript(exeDir, scriptPath, libName)) {
		ShowError("Could not find a valid launcher Lua file (Launch.lua).");
		return 1;
	}
	args[0] = scriptPath;
	for (int i = firstArg; i < argc; i++) {
		if (strncmp(argv[i], "-psn_", 5) != 0) {
			args[numArgs++] = argv[i];
		}
	}

	char libPath[PATH_MAX];
	void* lib = LoadRuntimeLibrary(exeDir, libName, libPath);
	if (!lib) {
		return 1;
	}

	typedef int (*RunLuaFileProc)(int, char**);
	RunLuaFileProc runLuaFile = (RunLuaFileProc)dlsym(lib, "RunLuaFileAsWin");
	if (!runLuaFile) {
		ShowError("'%s' does not appear to be a Path of Building library.", libPath);
		return 1;
	}

	int status = runLuaFile(numArgs, args);
	free(args);
	return status;
}
