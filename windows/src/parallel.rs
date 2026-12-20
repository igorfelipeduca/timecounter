use super::*;

#[derive(Serialize, Default)]
pub struct Parallel {
    clock: i64,
    projects: HashMap<String, i64>,
    pub each: HashMap<i64, i64>,
}

// Prefix duration with at least two active timers. Each entry gets only its
// share of that duration, even when three or more timers overlap.
pub fn measure(entries: &[Entry], from: &str) -> Parallel {
    let mut events = Vec::with_capacity(entries.len() * 2);
    for (i, e) in entries.iter().enumerate() {
        if e.seconds <= 0 {
            continue;
        }
        let Some(t) = stored_time(e.start.as_str().max(from)) else {
            continue;
        };
        let start = t.and_utc().timestamp();
        events.push((start, 1i64, i));
        events.push((start + e.seconds, -1, i));
    }
    events.sort_unstable();
    let mut result = Parallel::default();
    let (mut active, mut total, mut last) = (0, 0, 0);
    let mut prefix = vec![0; entries.len()];
    for (at, delta, i) in events {
        if active > 0 {
            result.clock += at - last
        }
        if active > 1 {
            total += at - last
        }
        if delta > 0 {
            prefix[i] = total
        } else if total > prefix[i] {
            let span = total - prefix[i];
            let e = &entries[i];
            result.each.insert(e.id, span);
            *result.projects.entry(e.project.clone()).or_default() += span;
        }
        active += delta;
        last = at;
    }
    result
}

#[test]
fn triple_overlap_is_counted_once_per_entry() {
    let entries = [(0, 60), (20, 20), (30, 50), (80, 10)]
        .into_iter()
        .enumerate()
        .map(|(i, (s, seconds))| Entry {
            id: i as i64,
            task_id: 1,
            task: String::new(),
            project: "p".into(),
            color: String::new(),
            folder: None,
            start: fmt_dt(dt("2026-12-11 10:00:00").unwrap() + Duration::seconds(s)),
            end: None,
            seconds,
            rate: 0.,
            amount: 0.,
            source: String::new(),
        })
        .collect::<Vec<_>>();
    let p = measure(&entries, "2026-12-11 00:00:00");
    assert_eq!(p.clock, 90);
    assert_eq!(p.each, HashMap::from([(0, 40), (1, 20), (2, 30)]));
    assert_eq!(p.projects["p"], 90);
}
