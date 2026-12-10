const { S3Client, GetObjectCommand } = require('@aws-sdk/client-s3');
const { getSignedUrl } = require('@aws-sdk/s3-request-presigner');
module.exports=async(req,res)=>{
 if(req.method!=='GET')return res.status(405).end();
 const region=process.env.B2_REGION,bucket=process.env.B2_BUCKET_NAME,keyId=process.env.B2_KEY_ID,appKey=process.env.B2_APPLICATION_KEY;
 const endpoint=process.env.B2_ENDPOINT||`https://s3.${region}.backblazeb2.com`,key=String(req.query.key||'');
 if(!region||!bucket||!keyId||!appKey)return res.status(503).end('Storage is not configured.');
 if(!key.startsWith('products/')||key.includes('..')||key.length>500)return res.status(404).end();
 try{
  const s3=new S3Client({region,endpoint,forcePathStyle:true,credentials:{accessKeyId:keyId,secretAccessKey:appKey}});
  const url=await getSignedUrl(s3,new GetObjectCommand({Bucket:bucket,Key:key}),{expiresIn:3600});
  res.setHeader('Cache-Control','public, max-age=300, s-maxage=1800');return res.redirect(302,url);
 }catch(e){console.error('B2 public image error',e);return res.status(404).end();}
};