//! A single background thread that runs only the most recently requested work.
//!
//! Skipping through tracks quickly used to spawn a waveform decode, a cover-art extraction
//! and neighbour prefetches per skip, none of which could be stopped. They piled up, each
//! reading (and, for iCloud Drive files, downloading) whole audio files, and starved the
//! load of the track actually being played. A [`LatestJobWorker`] keeps one thread per kind
//! of work: submitting new jobs drops the ones still waiting and tells the running one to stop.

use std::collections::VecDeque;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Condvar, Mutex};
use std::thread;

/// Work run on a [`LatestJobWorker`]; it should poll the token and return early once cancelled.
pub(crate) type Job = Box<dyn FnOnce(&CancelToken) + Send + 'static>;

/// Tells a running job whether newer work has replaced it.
pub(crate) struct CancelToken {
    generation: u64,
    latest: Arc<AtomicU64>,
}

impl CancelToken {
    pub(crate) fn is_cancelled(&self) -> bool {
        self.latest.load(Ordering::Acquire) != self.generation
    }
}

struct Queue {
    jobs: VecDeque<(u64, Job)>,
    thread_started: bool,
}

struct Shared {
    queue: Mutex<Queue>,
    wake: Condvar,
    latest: Arc<AtomicU64>,
    shutdown: AtomicBool,
}

pub(crate) struct LatestJobWorker {
    name: &'static str,
    shared: Arc<Shared>,
}

impl LatestJobWorker {
    /// Creates the worker; its thread is spawned on the first submitted job.
    pub(crate) fn new(name: &'static str) -> Self {
        Self {
            name,
            shared: Arc::new(Shared {
                queue: Mutex::new(Queue {
                    jobs: VecDeque::new(),
                    thread_started: false,
                }),
                wake: Condvar::new(),
                latest: Arc::new(AtomicU64::new(0)),
                shutdown: AtomicBool::new(false),
            }),
        }
    }

    /// Cancels the running job, drops all waiting ones, and queues `jobs` to run in order.
    pub(crate) fn replace(&self, jobs: Vec<Job>) {
        let Ok(mut queue) = self.shared.queue.lock() else {
            return;
        };
        let generation = self.shared.latest.fetch_add(1, Ordering::AcqRel) + 1;
        queue.jobs.clear();
        queue.jobs.extend(jobs.into_iter().map(|job| (generation, job)));
        if queue.jobs.is_empty() {
            return;
        }
        if !queue.thread_started {
            let shared = Arc::clone(&self.shared);
            let spawned = thread::Builder::new()
                .name(self.name.into())
                .spawn(move || run(shared));
            if spawned.is_err() {
                queue.jobs.clear();
                return;
            }
            queue.thread_started = true;
        }
        drop(queue);
        self.shared.wake.notify_one();
    }

    /// Cancels the running job and drops all waiting ones.
    pub(crate) fn cancel(&self) {
        self.replace(Vec::new());
    }
}

impl Drop for LatestJobWorker {
    fn drop(&mut self) {
        // The thread is not joined: a job may be blocked in file I/O, and dropping the
        // controller must not wait for it. It exits after that job returns.
        self.shared.shutdown.store(true, Ordering::Release);
        self.shared.latest.fetch_add(1, Ordering::AcqRel);
        if let Ok(mut queue) = self.shared.queue.lock() {
            queue.jobs.clear();
        }
        self.shared.wake.notify_all();
    }
}

fn run(shared: Arc<Shared>) {
    loop {
        let (generation, job) = {
            let Ok(mut queue) = shared.queue.lock() else {
                return;
            };
            loop {
                if shared.shutdown.load(Ordering::Acquire) {
                    return;
                }
                if let Some(next) = queue.jobs.pop_front() {
                    break next;
                }
                queue = match shared.wake.wait(queue) {
                    Ok(guard) => guard,
                    Err(_) => return,
                };
            }
        };
        let token = CancelToken {
            generation,
            latest: Arc::clone(&shared.latest),
        };
        if !token.is_cancelled() {
            job(&token);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::mpsc;
    use std::time::Duration;

    #[test]
    fn replacing_jobs_cancels_running_and_drops_waiting_work() {
        let worker = LatestJobWorker::new("test-latest-job");
        let (started_tx, started_rx) = mpsc::channel();
        let (done_tx, done_rx) = mpsc::channel::<&'static str>();

        let first_done = done_tx.clone();
        let skipped_done = done_tx.clone();
        worker.replace(vec![
            Box::new(move |token: &CancelToken| {
                started_tx.send(()).unwrap();
                while !token.is_cancelled() {
                    thread::sleep(Duration::from_millis(1));
                }
                first_done.send("first-cancelled").unwrap();
            }),
            Box::new(move |_: &CancelToken| skipped_done.send("stale").unwrap()),
        ]);
        started_rx.recv_timeout(Duration::from_secs(5)).unwrap();

        worker.replace(vec![Box::new(move |token: &CancelToken| {
            assert!(!token.is_cancelled());
            done_tx.send("latest").unwrap();
        })]);

        let timeout = Duration::from_secs(5);
        assert_eq!(done_rx.recv_timeout(timeout).unwrap(), "first-cancelled");
        assert_eq!(done_rx.recv_timeout(timeout).unwrap(), "latest");
        assert!(done_rx.recv_timeout(Duration::from_millis(50)).is_err());
    }
}
