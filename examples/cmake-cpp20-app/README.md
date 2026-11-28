# Example: CMake C++20 worker

```bash
heroku create my-cpp-worker --stack heroku-24
heroku buildpacks:set https://github.com/Badmunda05/heroku-buildpack-cpp
git push heroku main          # (run by you; nothing in this repository deploys anything)
heroku ps:scale worker=1
heroku logs --tail
```

* `Procfile` declares a **worker** (this program is not a web server and binds no port).
* The project pins C++20 in `CMakeLists.txt`, so the buildpack does not override it.
* `heroku ps:stop worker` sends SIGTERM; the program finishes its loop and exits with status 0.
