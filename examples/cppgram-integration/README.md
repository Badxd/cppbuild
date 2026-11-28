# Example: CppGram integration

Copy `.cpp-buildpack`, `Procfile` and `app.json` into the root of **your** CppGram project and adjust
`my_bot` to the name of your CMake executable target. Nothing in your CppGram sources or CMake files
needs to change. Credentials (`API_ID`, `API_HASH`, `BOT_TOKEN`) are Heroku config vars, never files.
See `CPPGRAM_INTEGRATION.md` for the full guide and the honest list of what has and has not been tested.
