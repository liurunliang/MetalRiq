#pragma once

#include <string>

namespace rhf::macos
{
bool IsRunningInsideAppBundle();
std::string GetAppDisplayName();
std::string GetDefaultUserDirectory();
std::string GetDefaultGameDataDirectory();
std::string GetBundledGameDataDirectory();
bool IsValidSOMJ01Directory(const std::string& dir_path);
void EnsureDefaultConfig(const std::string& user_dir);
bool PromptAndImportGameData(const std::string& dest_game_dir);
void ShowErrorAlert(const std::string& title, const std::string& message);
}  // namespace rhf::macos
