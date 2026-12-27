///|
extern "js" fn size(i : Int32) -> Int32 =
  #| i => globalThis.transferWeaveHost.sizes[i]

///|
extern "js" fn read(i : Int32, p : Int32, n : Int32) -> Bytes =
  #| (i,p,n) => globalThis.transferWeaveHost.read(i,p,n)

///|
extern "js" fn send(b : Bytes) -> Unit =
  #| b => globalThis.transferWeaveHost.send(b)

///|
#export_name("run")
pub fn run(
  request : String,
  count : Int32,
  dictionary : String,
  has_dictionary : Bool,
) -> String {
  try {
    let sources = []
    for i in 0..<count {
      let file = i
      sources.push(@x.Source::new(size(file), (p, n) => read(file, p, n)))
    }
    let dictionary = if has_dictionary { Some(dictionary) } else { None }
    let result = @x.execute(request, sources, b => send(b), dictionary?)
    let response : Json = { "ok": true, "result": result }
    response.stringify()
  } catch {
    e => {
      let response : Json = { "ok": false, "error": Json(e.description()) }
      response.stringify()
    }
  }
}
