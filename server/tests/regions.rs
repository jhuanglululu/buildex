//! Which regions a script may save, and how many there can be.

use buildex_server::regions::{Draft, Regions, Source};

fn draft(name: &str) -> Draft {
    Draft {
        name: name.to_owned(),
        bounds: [0, 0, 0, 1, 1, 1],
        tags: None,
        color: None,
        description: None,
    }
}

#[test]
fn a_script_takes_no_name_of_somebody_else() {
    let mut regions = Regions::default();
    let mut save = |script: &str, branch: &str, name: &str| {
        let saved = regions.save_script(script, branch, vec![draft(name)]);
        saved.map(|_| ()).map_err(|error| error.code)
    };
    let taken = Err("region_name_taken");
    assert_eq!(save("a.py", "main", "gate"), Ok(()));
    assert_eq!(save("a.py", "other", "gate"), Ok(()));
    assert_eq!(save("b.py", "main", "gate"), taken);
    assert_eq!(save("b.py", "other", "gate"), taken);
    assert_eq!(save("b.py", "third", "gate"), taken);
    // Only the script's own worktree has this one.
    assert_eq!(save("a.py", "other", "well"), Ok(()));
    assert_eq!(save("b.py", "other", "well"), taken);
    assert_eq!(save("b.py", "main", "well"), Ok(()));

    regions.put(draft("spawn"), None, Source::Player).unwrap();
    let saved = regions.save_script("a.py", "other", vec![draft("spawn")]);
    assert_eq!(saved.unwrap_err().code, "region_name_taken");
    // It would be the name of a worktree's region.
    let put = regions.put(draft("spawn+other"), None, Source::Agent);
    assert_eq!(put.unwrap_err().code, "invalid_region_name");
}

#[test]
fn each_branch_has_room_for_1024_regions() {
    let mut regions = Regions::default();
    let many = |count: usize| (0..count).map(|i| draft(&format!("r{i}"))).collect();
    let mut save = |branch: &str, count: usize| {
        let saved = regions.save_script("a.py", branch, many(count));
        saved.map(|_| ()).map_err(|error| error.code)
    };
    assert_eq!(save("other", 1025), Err("region_limit"));
    assert_eq!(save("other", 1024), Ok(()));
    assert_eq!(save("main", 1023), Ok(()));
    regions.put(draft("last"), None, Source::Agent).unwrap();
    let put = regions.put(draft("one-more"), None, Source::Agent);
    assert_eq!(put.unwrap_err().code, "region_limit");
}
