use core.vec.Vec;

class Resource {
    pub value: i32;
    new(value: i32) { self.value = value; }
    pub refresh(var self): async { sleepMillis(1); self.value += 1; }
    drop() { println(self.value); }
}

fn prepare(): async Vec<Resource> {
    var resources = Vec<Resource>.new();
    resources.push(Resource.new(40));
    yieldNow();
    resources.push(Resource.new(1));
    return resources;
}

fn main(): async i32 {
    var resources = prepare();
    var resource = Resource.new(0);
    resource.refresh();
    sleepMillis(1);
    resources.push(resource);
    assert(resources.at(0).value + resources.at(1).value + resources.at(2).value == 42);
    return 0;
}
