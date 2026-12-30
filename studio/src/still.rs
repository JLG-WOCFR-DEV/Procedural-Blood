//! `studio-still PARTS [PICTURE.png] -- [RUNE'S FLAGS]`: the window drawn from recorded parts. With
//! `--script` it also prints what was done.

fn main() {
    let mut mine: Vec<String> = std::env::args().skip(1).collect();
    let cut = mine.iter().position(|a| a == "--").unwrap_or(mine.len());
    let theirs = mine.split_off(cut).into_iter().skip(1).collect();
    let done = || -> Result<(), String> {
        let parts = std::fs::read_to_string(mine.first().ok_or("which parts?")?).map_err(|e| e.to_string())?;
        let picture = mine.get(1).map(std::fs::read).transpose().map_err(|e| e.to_string())?;
        pblood_studio::still(&parts, picture.as_deref(), theirs)
    };
    if let Err(why) = done() {
        eprintln!("studio-still: {why}");
        std::process::exit(1);
    }
}
