CXX ?= g++
CXXFLAGS += -pthread
all: worker
worker: worker.cpp
	$(CXX) $(CXXFLAGS) worker.cpp -o worker
