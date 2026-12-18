use super::*;

fn fixture() -> Connection {
    let c = Connection::open_in_memory().unwrap();
    c.execute_batch(schema::SQL).unwrap();
    c.execute_batch(
        "INSERT INTO projects(id,name,rate) VALUES(1,'Work',60);
         INSERT INTO tasks(id,project_id,name) VALUES(1,1,'Design'),(2,1,'Writing');
         INSERT INTO entries(id,task_id,start,end) VALUES
          (1,1,'2021-01-29 12:00:00','2021-02-02 10:00:00'),
          (2,2,'2021-01-31 22:00:00','2021-02-01 00:00:00'),
          (3,2,'2021-01-31 23:55:00','2021-02-01 00:05:00'),
          (4,1,'2021-02-01 08:10:00','2021-02-01 09:00:00'),
          (5,2,'2021-02-01 08:10:00','2021-02-01 08:20:00'),
          (6,1,'2021-02-02 00:00:00','2021-02-02 00:01:00');
         INSERT INTO entries(id,task_id,start,source) VALUES(7,2,'2021-01-30 10:00:00','codex');",
    )
    .unwrap();
    c
}

#[test]
fn periods_preserve_overlap_order_clipping_and_open_entries() {
    let c = fixture();
    for (from, to) in [
        ("2021-02-01 00:00:00", "2021-02-02 00:00:00"),
        ("2021-02-01 08:15:00", "2021-02-01 08:45:00"),
        ("2021-01-01 00:00:00", "2021-02-01 00:00:00"),
        ("2020-05-01 00:00:00", "2020-06-01 00:00:00"),
    ] {
        let mut reference = c
            .prepare(
                "SELECT id FROM entries WHERE coalesce(end,?1)>?2 AND start<?3
             ORDER BY start DESC,id DESC",
            )
            .unwrap();
        let expected = reference
            .query_map(params![now(), from, to], |r| r.get::<_, i64>(0))
            .unwrap()
            .collect::<Result<Vec<_>, _>>()
            .unwrap();
        let rows = all_entries(&c, from, to).unwrap();
        assert_eq!(rows.iter().map(|r| r.id).collect::<Vec<_>>(), expected);
    }
    let rows = all_entries(&c, "2021-02-01 00:00:00", "2021-02-02 00:00:00").unwrap();
    assert_eq!(
        rows.iter().map(|r| (r.id, r.seconds)).collect::<Vec<_>>(),
        [(5, 600), (4, 3000), (3, 300), (7, 86400), (1, 86400)]
    );
}

#[test]
fn stored_timestamps_match_the_import_parser() {
    for value in [
        "2024-02-29 23:59:59",
        "2024-02-29T00:01:02",
        "2023-02-29 00:00:00",
        "2021-1-1 1:2:3",
        "2020-12-31 23:59:60",
        "2021-12-00 00:00:00",
        "2021-03-01 26:00:00",
        "2021-12-01 00:00:7x",
        "not a timestamp",
        "",
    ] {
        assert_eq!(stored_time(value), dt(value), "{value}");
    }
}

#[test]
fn active_task_survives_switch_and_stop() {
    let c = fixture();
    let running = || {
        all_tasks(&c)
            .unwrap()
            .into_iter()
            .filter(|t| t.running)
            .map(|t| (t.id, t.source))
            .collect::<Vec<_>>()
    };
    assert_eq!(running(), [(2, "codex".to_string())]);
    c.execute_batch(
        "UPDATE entries SET end='2021-02-01 01:00:00' WHERE id=7;
                     INSERT INTO entries(task_id,start) VALUES(1,'2021-02-02 10:00:00');",
    )
    .unwrap();
    assert_eq!(running(), [(1, "manual".to_string())]);
    c.execute(
        "UPDATE entries SET end='2021-02-02 11:00:00' WHERE end IS NULL",
        [],
    )
    .unwrap();
    assert!(running().is_empty());
    assert_eq!(all_tasks(&c).unwrap().len(), 2);
}

#[test]
fn moving_folders_and_tasks_keeps_them_in_one_project() {
    let c = fixture();
    c.execute_batch(
        "INSERT INTO projects(id,name) VALUES(2,'Home');
         INSERT INTO folders(id,project_id,name) VALUES(1,1,'Sprint');
         UPDATE tasks SET folder_id=1 WHERE id=1;",
    )
    .unwrap();
    let placed = |id: i64| -> (i64, Option<i64>) {
        c.query_row("SELECT project_id,folder_id FROM tasks WHERE id=?", [id], |r| Ok((r.get(0)?, r.get(1)?))).unwrap()
    };
    write_folder(&c, Some(1), 2, "Sprint", None, None, true).unwrap();
    assert_eq!(placed(1), (2, Some(1)));
    write_task(&c, Some(2), 1, Some(1), "Writing").unwrap();
    assert_eq!(placed(2), (1, None));
    write_task(&c, Some(2), 2, Some(1), "Writing").unwrap();
    assert_eq!(placed(2), (2, Some(1)));
}
