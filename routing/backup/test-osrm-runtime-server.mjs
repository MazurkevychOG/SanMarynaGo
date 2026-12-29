import http from 'node:http';
const port = Number(process.argv[2]);
if (!Number.isInteger(port) || port < 1024 || port > 65535) process.exit(2);
const server = http.createServer((req, res) => {
  res.setHeader('content-type', 'application/json');
  if (req.url.startsWith('/nearest/')) {
    res.end(JSON.stringify({code:'Ok',waypoints:[{location:[0,0],distance:0}]}));
    return;
  }
  if (req.url.startsWith('/route/')) {
    res.end(JSON.stringify({code:'Ok',routes:[{distance:1200,duration:300,legs:[{steps:[{name:'Test road',distance:1200,duration:300,maneuver:{type:'depart'}}]}]}],waypoints:[{distance:0,location:[0,0]},{distance:0,location:[1,1]}]}));
    return;
  }
  res.statusCode = 404; res.end('{}');
});
server.listen(port, '127.0.0.1');
