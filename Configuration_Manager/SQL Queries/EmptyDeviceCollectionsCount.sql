SELECT COUNT(*) AS EmptyDeviceCollections
FROM dbo.v_Collection
WHERE CollectionType = 2
  AND MemberCount = 0
  AND CollectionID NOT LIKE 'SMS%'