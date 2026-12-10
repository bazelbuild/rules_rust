use clap::{Arg, ArgAction, Command};

fn main() {
    let matches = Command::new("Number Printer")
        .about("Print some numbers")
        .arg(Arg::new("rng").help("Print a random number").action(ArgAction::SetTrue))
        .arg(
            Arg::new("num")
                .help("Print this number")
                .num_args(1),
        )
        .get_matches();

    let num = match matches.get_one::<String>("num") {
        Some(value) => value.parse::<i32>().unwrap(),
        None => 1337,
    };

    if matches.get_flag("rng") {
        println!("{}", printer::say_random_number());
    } else {
        println!("{}", printer::say_number(num));
    }
}
